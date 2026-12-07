/**
 * Session storage and management
 */

import fs from "node:fs/promises";
import path from "node:path";
import { randomBytes } from "node:crypto";
import type { Message, Session } from "../types/index.js";
import { getPaths, ensureDirectories } from "../config/paths.js";
import { logger } from "../logger/index.js";
import { loadAppState } from "../app-state/index.js";
import { EXPERTS_MAX, normalizeExpertIds } from "../experts/index.js";

const SESSION_METADATA_ROLE = "system";
const DEFAULT_SESSION_TITLE = "New Chat";

/**
 * 修掉历史里不成对的 `tool_calls`。
 *
 * 协议要求：一条 `assistant.tool_calls` 后面必须紧跟每个 `tool_call_id` 的
 * `tool` 结果。做不到时，请求会被服务商直接拒绝（DeepSeek 与 Command Code
 * 都会，只是报错文案不同）。历史里一旦混进这种结构，**这个会话之后就再也发不出去**，
 * 表现成「过一会儿又能用了」「换个服务商就好了」「心得模块不能用但聊天可以」——
 * 全是因为那一条坏记录。
 *
 * 写路径已经在 `chat/index.ts` 用 `fixUnmatchedToolCalls` 补齐了；这里处理的是
 * **已经落盘的旧数据**：读的时候补一条占位结果，用户不必删会话。
 *
 * 只读侧修补、不回写文件：读路径不该悄悄改用户数据。
 */
export function repairToolCallPairing(messages: Message[]): void {
  // 先把已有的 tool 结果按 id 收起来。它们可能并不紧挨着提出它们的那条
  // assistant：折叠游标切在半截、落盘顺序错了、或者中间插进了一条用户消息。
  // 服务商不认「前面某个地方有 tool_calls」，只认「紧挨着的上一条」。
  // 对不上的就丢掉；缺结果的补一条占位。修完之后，任何一条 tool 的上一条
  // 都是带着它的 id 的 assistant。
  const pool = new Map<string, Message>();
  for (const msg of messages) {
    if (msg.role === "tool" && msg.tool_call_id && !pool.has(msg.tool_call_id)) {
      pool.set(msg.tool_call_id, msg);
    }
  }
  const next: Message[] = [];
  for (const msg of messages) {
    if (msg.role === "tool") continue;
    next.push(msg);
    if (msg.role !== "assistant" || !msg.tool_calls?.length) continue;
    for (const tc of msg.tool_calls) {
      const existing = pool.get(tc.id);
      if (existing) {
        next.push(existing);
        pool.delete(tc.id);
        continue;
      }
      next.push({
        id: generateId(),
        role: "tool",
        content: "（这条工具调用当时没有执行完成）",
        timestamp: msg.timestamp,
        tool_call_id: tc.id,
      });
    }
  }
  messages.splice(0, messages.length, ...next);
}

export function generateId(): string {
  return randomBytes(16).toString("hex");
}

function getSessionPath(sessionId: string, conversationsDir: string): string {
  return path.join(conversationsDir, `${sessionId}.jsonl`);
}

function createMetadataMessage(session: Session): Message {
  return {
    id: "meta",
    role: SESSION_METADATA_ROLE,
    content: "",
    timestamp: session.createdAt,
    metadata: {
      title: session.title,
      sessionId: session.id,
      createdAt: session.createdAt,
      updatedAt: session.updatedAt,
      lastProvider: session.lastProvider,
      lastModel: session.lastModel,
      lastThinkingEffort: session.lastThinkingEffort,
      ...(session.personId ? { personId: session.personId } : {}),
      ...(session.fold ? { fold: true } : {}),
      ...(session.experts?.length ? { experts: session.experts } : {}),
      ...(session.focusPersonId ? { focusPersonId: session.focusPersonId } : {}),
    },
  };
}

export async function listPersonSessions(personId: string, userDataDir?: string): Promise<Session[]> {
  const sessions = await listSessions(userDataDir);
  return sessions.filter((session) => session.personId === personId);
}

export async function listSessions(userDataDir?: string): Promise<Session[]> {
  const paths = getPaths(userDataDir);
  await ensureDirectories(paths);
  const files = await fs.readdir(paths.conversations);

  const sessions: Session[] = [];
  for (const file of files) {
    if (!file.endsWith(".jsonl")) continue;
    const sessionId = file.replace(".jsonl", "");
    try {
      sessions.push(await loadSession(sessionId, userDataDir));
    } catch (error) {
      logger.warn(`Failed to load session ${sessionId}: ${(error as Error).message}`);
    }
  }

  return sessions.sort((a, b) => new Date(b.updatedAt).getTime() - new Date(a.updatedAt).getTime());
}

export async function loadSession(sessionId: string, userDataDir?: string): Promise<Session> {
  const paths = getPaths(userDataDir);
  const sessionPath = getSessionPath(sessionId, paths.conversations);
  const content = await fs.readFile(sessionPath, "utf-8");
  const lines = content.trim().split("\n").filter(Boolean);

  const messages: Message[] = [];
  let sessionMeta: {
    title: string;
    createdAt: string;
    updatedAt: string;
    lastProvider?: string;
    lastModel?: string;
    lastThinkingEffort?: string;
    personId?: string;
    fold?: boolean;
    experts?: string[];
    focusPersonId?: string;
  } | null = null;

  for (const line of lines) {
    try {
      const msg = JSON.parse(line) as Message;
      if (msg.role === SESSION_METADATA_ROLE && msg.id === "meta") {
        sessionMeta = {
          title: (msg.metadata?.title as string) || "Untitled",
          createdAt: (msg.metadata?.createdAt as string) || msg.timestamp,
          updatedAt: (msg.metadata?.updatedAt as string) || msg.timestamp,
          lastProvider: msg.metadata?.lastProvider as string | undefined,
          lastModel: msg.metadata?.lastModel as string | undefined,
          lastThinkingEffort: msg.metadata?.lastThinkingEffort as string | undefined,
          personId: typeof msg.metadata?.personId === "string" && msg.metadata.personId ? msg.metadata.personId : undefined,
          fold: msg.metadata?.fold === true ? true : undefined,
          // 读路径也要收敛：jsonl 是人可改的，写进去的字段不保证合法（plan_experts §4）。
          experts: normalizeExpertIds(msg.metadata?.experts),
          focusPersonId: typeof msg.metadata?.focusPersonId === "string" && /^[A-Za-z0-9]+$/.test(msg.metadata.focusPersonId)
            ? msg.metadata.focusPersonId
            : undefined,
        };
      } else {
        messages.push(msg);
      }
    } catch (error) {
      logger.warn(`Failed to parse message in ${sessionPath}: ${(error as Error).message}`);
    }
  }

  repairToolCallPairing(messages);

  const firstMsg = messages[0];
  const lastMsg = messages[messages.length - 1];
  return {
    id: sessionId,
    title: sessionMeta?.title || "Untitled",
    createdAt: sessionMeta?.createdAt || firstMsg?.timestamp || new Date().toISOString(),
    updatedAt: sessionMeta?.updatedAt || lastMsg?.timestamp || new Date().toISOString(),
    messages,
    lastProvider: sessionMeta?.lastProvider,
    lastModel: sessionMeta?.lastModel,
    lastThinkingEffort: sessionMeta?.lastThinkingEffort,
    personId: sessionMeta?.personId,
    fold: sessionMeta?.fold,
    experts: sessionMeta?.experts,
    focusPersonId: sessionMeta?.focusPersonId,
  };
}

export async function saveSession(session: Session, userDataDir?: string): Promise<void> {
  const paths = getPaths(userDataDir);
  await ensureDirectories(paths);
  const sessionPath = getSessionPath(session.id, paths.conversations);

  const lines = [JSON.stringify(createMetadataMessage(session)), ...session.messages.map((msg) => JSON.stringify(msg))];
  await fs.writeFile(sessionPath, `${lines.join("\n")}\n`, "utf-8");
  logger.debug(`Saved session ${session.id} with ${session.messages.length} messages`);
}

function normalizeSessionTitle(title?: string): string {
  return title?.trim() || "";
}

async function getAutoSessionTitle(userDataDir?: string, baseTitle: string = DEFAULT_SESSION_TITLE): Promise<string> {
  const sessions = await listSessions(userDataDir);
  const existingTitles = new Set(sessions.map((session) => session.title));

  if (!existingTitles.has(baseTitle)) return baseTitle;

  let index = 2;
  while (existingTitles.has(`${baseTitle} ${index}`)) {
    index += 1;
  }
  return `${baseTitle} ${index}`;
}

export async function createSession(title?: string, userDataDir?: string, personId?: string): Promise<Session> {
  if (personId !== undefined && !/^[A-Za-z0-9]+$/.test(personId)) throw new Error("Invalid person");
  const finalTitle = normalizeSessionTitle(title) || await getAutoSessionTitle(userDataDir, personId ? "新对话" : DEFAULT_SESSION_TITLE);
  const now = new Date().toISOString();
  const session: Session = {
    id: generateId(),
    title: finalTitle,
    createdAt: now,
    updatedAt: now,
    messages: [],
    personId,
    // 人物分析会话必须折叠：多轮判断不能只靠预算从头部静默丢轮次
    // （plan_people_reply §5）。判据统一落在 `fold`，不靠调用方再传一次。
    ...(personId ? { fold: true } : {}),
  };
  await saveSession(session, userDataDir);
  logger.info(`Created session ${session.id}: ${finalTitle}`);
  return session;
}

/**
 * 打开/关闭某个会话的增量折叠。
 *
 * 心得会话是移动端懒建的，建的时候不带 `personId`，绑定之后才补这一笔；
 * 人物会话在 `createSession` 时已经写好，不需要再调。
 */
export async function setSessionFold(sessionId: string, fold: boolean, userDataDir?: string): Promise<Session> {
  const session = await loadSession(sessionId, userDataDir);
  const next = fold ? true : undefined;
  if (session.fold === next) return session;
  session.fold = next;
  session.updatedAt = new Date().toISOString();
  await saveSession(session, userDataDir);
  return session;
}

/**
 * 设置这条会话「提到的人」中被明确选定的那一个（阶段 2）。
 *
 * `undefined` 表示清空。只记 id，不记名字：名字的唯一真相是 `profile.md`，
 * 抄一份进会话就会改名后不一致。人物被删时这里留着一个读不到的 id，
 * 装配时会退化成「没有选定」，不报错。
 */
export async function setSessionFocusPerson(
  sessionId: string,
  personId: string | undefined,
  userDataDir?: string,
): Promise<Session> {
  const session = await loadSession(sessionId, userDataDir);
  const next = personId && /^[A-Za-z0-9]+$/.test(personId) ? personId : undefined;
  if (session.focusPersonId === next) return session;
  session.focusPersonId = next;
  session.updatedAt = new Date().toISOString();
  await saveSession(session, userDataDir);
  return session;
}

/**
 * 设置这条会话勾选的领域（plan_experts §4）。
 *
 * `[]` 表示清空。只校验形状与数量，**不**校验目录是否存在：
 * 领域目录可能被临时删掉再恢复，写名单不该因此失败；装配时读不到就跳过该段。
 * 但路径段必须合法——`../people` 这类值进名单，等于把越界检查拖到每一轮。
 */
export async function setSessionExperts(
  sessionId: string,
  experts: string[],
  userDataDir?: string,
): Promise<Session> {
  if (!Array.isArray(experts)) throw new Error("experts 必须是数组");
  if (experts.length > EXPERTS_MAX) throw new Error(`一次最多勾选 ${EXPERTS_MAX} 个领域`);
  const normalized = normalizeExpertIds(experts) ?? [];
  if (normalized.length !== experts.length) {
    throw new Error("领域名不合法或重复");
  }

  const session = await loadSession(sessionId, userDataDir);
  const next = normalized.length > 0 ? normalized : undefined;
  if (JSON.stringify(session.experts ?? []) === JSON.stringify(next ?? [])) return session;
  session.experts = next;
  session.updatedAt = new Date().toISOString();
  await saveSession(session, userDataDir);
  logger.info(`Session ${sessionId} experts: ${next?.join("、") ?? "(none)"}`);
  return session;
}

export async function renameSession(sessionId: string, title: string, userDataDir?: string): Promise<Session> {
  const normalizedTitle = normalizeSessionTitle(title);
  if (!normalizedTitle) {
    throw new Error("Session title is required");
  }

  const session = await loadSession(sessionId, userDataDir);
  session.title = normalizedTitle;
  session.updatedAt = new Date().toISOString();
  await saveSession(session, userDataDir);
  logger.info(`Renamed session ${session.id}: ${normalizedTitle}`);
  return session;
}

export async function deleteSession(sessionId: string, userDataDir?: string): Promise<void> {
  const paths = getPaths(userDataDir);
  await fs.unlink(getSessionPath(sessionId, paths.conversations));
  logger.info(`Deleted session ${sessionId}`);
}

export async function addMessage(sessionId: string, message: Message, userDataDir?: string): Promise<Session> {
  const session = await loadSession(sessionId, userDataDir);
  session.messages.push(message);
  session.updatedAt = new Date().toISOString();
  await saveSession(session, userDataDir);
  return session;
}

export async function replaceLastAssistantContent(sessionId: string, content: string, userDataDir?: string): Promise<void> {
  const session = await loadSession(sessionId, userDataDir);
  const message = [...session.messages].reverse().find((item) => item.role === "assistant");
  if (!message) return;
  message.content = content;
  session.updatedAt = new Date().toISOString();
  await saveSession(session, userDataDir);
}

export async function truncateSession(
  sessionId: string,
  messageId: string,
  userDataDir?: string,
): Promise<Session> {
  const session = await loadSession(sessionId, userDataDir);
  const index = session.messages.findIndex((msg) => msg.id === messageId);
  if (index === -1) {
    throw new Error(`Message ${messageId} not found in session ${sessionId}`);
  }
  session.messages = session.messages.slice(0, index);
  session.updatedAt = new Date().toISOString();
  await saveSession(session, userDataDir);
  logger.info(`Truncated session ${sessionId} at message ${messageId}, kept ${session.messages.length} messages`);
  return session;
}

/**
 * 重新生成的准备：把指定回答及其之后的内容删掉，返回那条提问。
 *
 * 为什么截到「这条回答」而不是「这条提问」：要重做的就是这条回答，提问本身
 * 要留着（下一步拿它再问一次，不新增一条一样的用户消息）。所以截断点是这条
 * assistant 消息，前一条 user 消息就是提问。
 *
 * 找不到这条回答、或它前面没有提问时返回 null —— 调用方据此回一句错误，
 * 不要静默重发（那会变成「什么都没做但界面上多了一条」）。
 */
export async function prepareRegenerate(
  sessionId: string,
  messageId: string,
  userDataDir?: string,
): Promise<{ session: Session; prompt: Message } | null> {
  const session = await loadSession(sessionId, userDataDir);
  const index = session.messages.findIndex((message) => message.id === messageId);
  if (index < 0) return null;
  if (session.messages[index]?.role !== "assistant") return null;
  // 往前找最近的一条 user：中间可能隔着工具消息。
  let promptIndex = index - 1;
  while (promptIndex >= 0 && session.messages[promptIndex]?.role !== "user") promptIndex -= 1;
  if (promptIndex < 0) return null;
  const prompt = session.messages[promptIndex]!;
  session.messages = session.messages.slice(0, index);
  session.updatedAt = new Date().toISOString();
  await saveSession(session, userDataDir);
  logger.info(`Regenerate ${sessionId}: dropped from ${messageId}, kept ${session.messages.length} messages`);
  return { session, prompt };
}

export async function getInitialSession(userDataDir?: string): Promise<Session> {
  const sessions = (await listSessions(userDataDir)).filter((session) => !session.personId);
  const appState = await loadAppState(userDataDir);

  if (appState.lastActiveSessionId) {
    const existing = sessions.find((session) => session.id === appState.lastActiveSessionId);
    if (existing) return existing;
  }

  if (sessions.length > 0) {
    return sessions[0];
  }

  return createSession(undefined, userDataDir);
}
