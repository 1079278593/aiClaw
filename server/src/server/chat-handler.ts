import { randomUUID } from "node:crypto";
import { resolveFsPolicy, type Config, type ProviderName } from "../config/index.js";
import { chatStream } from "../chat/index.js";
import type { ContextBudgetReport } from "../chat/context-budget.js";
import type { TokenSpeedSnapshot } from "../chat/speed.js";
import type { UsageRecord } from "../llm/types.js";
import type { getLogger } from "../logger/index.js";
import { loadSession, prepareRegenerate, setSessionFocusPerson } from "../session/index.js";
import { extractTextContent } from "../chat/context-budget.js";
import type { Client } from "./protocol.js";
import { sendToClient } from "./send.js";
import { buildAugmentedUserContent } from "./services/chat-content.js";
import { normalizeImageDataUrl } from "../media/image.js";
import { appendUsageRecord } from "./services/usage-store.js";
import { buildPersonContextSuffix, personIdFromThreadPath } from "../people/context.js";
import { buildMentionLines, type MentionContext } from "../people/mention.js";
import { createGetPersonSummaryTool } from "../people/summary.js";
import { createGetPeopleOverviewTool } from "../people/overview.js";
import { ORGANIZE_USER_TEXT, applyOrganizeResult, buildOrganizeMaterials, splitOrganizeReply, visibleBeforeMarker } from "../people/organize.js";
import { markManualOrganize, scheduleAutoOrganize } from "../people/auto-organize.js";
import { recordPersonInput } from "../people/input.js";
import { entriesAfter, getPersonRecord, readEntries, recordOrganizeOutcome } from "../people/store.js";
import { replaceLastAssistantContent } from "../session/index.js";
import { autoTitleSession } from "../session/auto-title.js";
import { classifyToolRisk, needsConfirmation, sessionGrantKey } from "../tools/risk.js";

const WRITE_PERMISSION_TOOLS = new Set(["write", "edit", "delete", "move", "web_search", "web_fetch"]);

/**
 * 按会话类型决定这一轮额外注册哪个只读工具。
 *
 * 人物会话给 `get_person_summary`（查这个人口中提到的别人）；
 * 其它会话给 `get_people_overview`（跨人物比较、找待回复）。
 *
 * 抽成一个函数是为了让「发送」和「重新生成」两条路径注册同一套工具：
 * 之前重新生成只给全局会话挂了 overview，人物会话重生成时连 summary 都没有，
 * 模型想回头再查一次提到的人会直接失败。
 */
export function extraToolsForSession(personId: string | undefined, config: Config) {
  return [
    personId
      ? createGetPersonSummaryTool()
      : createGetPeopleOverviewTool(resolveFsPolicy(config.fs)),
  ];
}

/** 旧的粗粒度判定（保留给测试与旧调用点）。新逻辑用 `classifyToolRisk`。 */
export function requiresToolPermission(client: Pick<Client, "writePermOpen">, toolName: string): boolean {
  return WRITE_PERMISSION_TOOLS.has(toolName) && !client.writePermOpen;
}

/** Active chat operations, keyed by sessionId. */
const activeChats = new Map<string, { controller: AbortController; runId: string }>();

export function cancelChat(
  sessionId: string,
  pendingPermissions?: Map<string, { resolve: (allowed: boolean) => void; sessionId: string }>,
): boolean {
  const activeChat = activeChats.get(sessionId);
  let cancelled = false;
  if (activeChat) {
    activeChat.controller.abort();
    activeChats.delete(sessionId);
    cancelled = true;
  }
  if (pendingPermissions) {
    for (const [requestId, entry] of pendingPermissions) {
      if (entry.sessionId === sessionId) {
        entry.resolve(false);
        pendingPermissions.delete(requestId);
        cancelled = true;
      }
    }
  }
  return cancelled;
}

function getModelModal(config: Config, provider: ProviderName, model: string): "l" | "vl" {
  return config.providers[provider]?.models.find((item) => item.id === model)?.modal ?? "l";
}

function buildPermissionDetails(toolName: string, input: Record<string, unknown>): Record<string, string> {
  const str = (value: unknown, max: number) => String(value ?? "").slice(0, max);
  const list = (value: unknown, max: number) => Array.isArray(value)
    ? value.map((item) => String(item)).join("\n").slice(0, max)
    : str(value, max);
  if (toolName === "write") return { path: str(input.path, 200), preview: str(input.content, 100) };
  if (toolName === "edit") return { path: str(input.path, 200), oldPreview: str(input.old_string, 80), newPreview: str(input.new_string, 80) };
  if (toolName === "delete") return { path: str(input.path, 200) };
  if (toolName === "move") return { path: str(input.path, 200), newPath: str(input.new_path, 200) };
  if (toolName === "web_search") return { query: str(input.query, 500) };
  if (toolName === "web_fetch") return { urls: input.url ? str(input.url, 1000) : list(input.urls, 1000) };
  return {};
}

export async function processChatMessage(options: {
  client: Client;
  sessionId: string;
  content: string;
  images?: Array<{ url: string; path?: string }>;
  provider: ProviderName;
  model: string;
  thinkingEffort?: string;
  previewPath?: string;
  selectedPreviewText?: string;
  threadPath?: string;
  captureJob?: "organize";
  focusPersonId?: string;
  pendingPermissions: Map<string, { resolve: (allowed: boolean) => void; sessionId: string }>;
  config: Config;
  logger: ReturnType<typeof getLogger>;
}): Promise<void> {
  const { client, sessionId, content, images, provider, model, thinkingEffort, previewPath, selectedPreviewText, threadPath, captureJob, focusPersonId, pendingPermissions, config, logger } = options;
  const confirmMode = config.fs?.confirm ?? "session";
  
  // Abort any existing chat for this session
  cancelChat(sessionId, pendingPermissions);
  const runId = randomUUID();
  const controller = new AbortController();
  activeChats.set(sessionId, { controller, runId });
  let sequence = 0;
  const sendChatEvent = <T extends { type: string }>(event: T): void => {
    sendToClient(client, { ...event, sessionId, runId, sequence: ++sequence } as Parameters<typeof sendToClient>[1]);
  };
  /** 手动整理期间登记的人。`finally` 里要用，所以提到 try 外。 */
  let manualOrganizePerson: string | undefined;

  try {
    if (images?.length && getModelModal(config, provider, model) !== "vl") {
      sendToClient(client, { type: "error", sessionId, message: "当前模型不支持图片，请切换到视觉模型后再发送" });
      return;
    }

    let normalizedImages = images;
    try {
      normalizedImages = images?.length
        ? await Promise.all(images.map(async (image) => ({ ...image, url: await normalizeImageDataUrl(image.url) })))
        : images;
    } catch (error) {
      sendToClient(client, { type: "error", sessionId, message: (error as Error).message });
      return;
    }
    const personId = personIdFromThreadPath(threadPath);
    let contextSuffix: string | undefined;
    let visibleContent = content;
    let organizeLastAt: string | undefined;
    const organizing = captureJob === "organize";
    /** 这一轮「提到的人」按谁算：本轮显式选择 > 会话上记住的 > 无。 */
    let focus: string | undefined = personId ? focusPersonId : undefined;
    if (captureJob && captureJob !== "organize") {
      sendToClient(client, { type: "error", sessionId, message: "未知的整理任务" });
      return;
    }
    if (organizing && !personId) {
      sendToClient(client, { type: "error", sessionId, message: "没有选中的人" });
      return;
    }
    // 手动整理期间自动整理让路（手动是人的明确意图，优先级更高）。
    if (organizing && personId) {
      markManualOrganize(personId, true);
      manualOrganizePerson = personId;
    }
    if (personId) {
      let record: Awaited<ReturnType<typeof getPersonRecord>>;
      try {
        record = await getPersonRecord(personId);
      } catch {
        sendToClient(client, { type: "error", sessionId, message: "文件不存在或已被删除" });
        return;
      }
      if (organizing) {
        const fresh = entriesAfter(await readEntries(personId), record.person.organizedAt);
        if (fresh.length === 0) {
          sendToClient(client, { type: "error", sessionId, message: "没有新的原文" });
          return;
        }
        organizeLastAt = fresh.at(-1)?.at;
        visibleContent = ORGANIZE_USER_TEXT;
        contextSuffix = buildOrganizeMaterials(record.digest, record.profile, fresh);
      } else {        // 阶段 2：用户原话先落 entries.jsonl，再开始这一轮分析。
        // 会话写失败、生成失败都不影响这条原文。
        if (content.trim()) {
          try {
            const saved = await recordPersonInput(personId, content);
            visibleContent = saved.visibleContent;
          } catch (error) {
            sendToClient(client, {
              type: "error",
              sessionId,
              message: `原文没有写入，这一轮没有开始：${(error as Error).message}`,
            });
            return;
          }
        }
        const mention: MentionContext = await buildMentionLines({
          // 用截断后的正文：给模型一张它看不到名字的卡片没有意义。
          text: visibleContent,
          currentId: personId,
          // 人选过的那个优先：他说「他老婆」这种没写名字的句子也该认得。
          chosenId: focus ?? (await loadSession(sessionId).catch(() => null))?.focusPersonId,
        }).catch(() => ({ lines: [] as string[] }));
        // 多命中且无法裁决：这一轮照常回答（不阻塞），但把候选推给界面。
        // 人选了之后下一轮按 id 注入，不用再靠猜名字。
        if (mention.candidates?.length) {
          sendChatEvent({
            type: "personMentionChoice",
            labels: mention.candidates.flatMap((item) => item.labels).slice(0, 4),
            candidates: mention.candidates.map((item) => ({
              personId: item.personId,
              name: item.name,
              relation: item.relation,
              linkType: item.linkType,
            })),
          });
        } else if (mention.person) {
          // 这一轮已经认得是谁（名字唯一，或人选过）：记在会话上，
          // 下一轮「他老婆」这种没写名字的句子还能接上。
          focus = mention.person.id;
          if (focusPersonId !== mention.person.id) {
            await setSessionFocusPerson(sessionId, mention.person.id).catch(() => undefined);
          }
        }
        contextSuffix = buildPersonContextSuffix({
          id: personId,
          profile: record.profile,
          current: record.current,
          mentionedLines: mention.lines,
          previewPath,
          selectedPreviewText,
        });
      }
    }

    const userMessageId = randomUUID();
    sendChatEvent({ type: "chatStart", userMessageId });
    const { llmUserContent, persistedUserContent } = buildAugmentedUserContent(
      visibleContent,
      organizing ? undefined : normalizedImages,
      organizing ? undefined : previewPath,
      organizing ? undefined : selectedPreviewText,
      contextSuffix
        ? { contextSuffix, persistPlain: true, persistContent: personId && !organizing ? content : undefined }
        : undefined,
    );
    let fullResponse = "";
    let rawResponse = "";
    let usage: UsageRecord | undefined;
    let contextUsage: UsageRecord | undefined;
    let budget: ContextBudgetReport | undefined;
    let tokenSpeed: TokenSpeedSnapshot | undefined;

    for await (const result of chatStream(sessionId, llmUserContent, config, {
      provider,
      model,
      thinkingEffort,
      persistedUserContent,
      userMessageId,
      signal: controller.signal,
      omitTools: organizing,
      organizing,
      ...(!organizing
        ? { extraTools: extraToolsForSession(personId, config) }
        : {}),
      onToolCall: (name, input, callId) => sendChatEvent({ type: "toolCall", name, input, callId }),
      onToolResult: (name, resultContent, isError, callId) => sendChatEvent({ type: "toolResult", name, content: resultContent, isError, callId }),
      onLoopProgress: (progress) =>
        sendChatEvent({ type: "loopProgress", round: progress.round, toolCalls: progress.toolCalls, maxToolCalls: progress.maxToolCalls }),
      checkPermission: async (toolName, input) => {
        // 分级授权：safe 免确认；session 同会话同类只问一次；always 每次都问。
        // writePermOpen 仍然代表「本会话已全量放行」，保留给旧前端开关。
        if (client.writePermOpen) return true;
        const risk = classifyToolRisk(toolName, input, confirmMode);
        const key = sessionGrantKey(toolName, input);
        const grants = (client.grants ??= new Set<string>());
        if (!needsConfirmation(risk, grants, key)) return true;
        const requestId = randomUUID();
        sendChatEvent({
          type: "toolPermissionRequest",
          requestId,
          toolName,
          risk,
          details: buildPermissionDetails(toolName, input),
        });
        const allowed = await new Promise<boolean>((resolve) =>
          pendingPermissions.set(requestId, { resolve, sessionId }));
        // 用户点了「允许」→ 记住这一档，后续同类操作不再打扰。
        if (allowed && risk === "session") grants.add(key);
        return allowed;
      },
    })) {
      if (!result.done) {
        if (result.reasoning) sendChatEvent({ type: "chatReasoning", chunk: result.chunk });
        else if (result.tokenSpeed) sendChatEvent({ type: "chatSpeed", ...result.tokenSpeed });
        else if (organizing) {
          rawResponse += result.chunk;
          const visible = visibleBeforeMarker(rawResponse);
          const delta = visible.slice(fullResponse.length);
          if (delta) {
            fullResponse = visible;
            sendChatEvent({ type: "chatChunk", chunk: delta });
          }
        } else {
          fullResponse += result.chunk;
          sendChatEvent({ type: "chatChunk", chunk: result.chunk });
        }
      } else {
        if (result.cancelled) {
          sendChatEvent({ type: "chatCancelled", fullResponse });
          return;
        }
        usage = result.usage;
        contextUsage = result.contextUsage;
        budget = result.budget;
        tokenSpeed = result.tokenSpeed;
      }
    }

    if (organizing) {
      const split = splitOrganizeReply(rawResponse);
      const delta = split.brief.slice(fullResponse.length);
      if (delta) {
        fullResponse = split.brief;
        sendChatEvent({ type: "chatChunk", chunk: delta });
      } else {
        fullResponse = split.brief;
      }
      await replaceLastAssistantContent(sessionId, split.brief);
      if (!split.brief) {
        sendToClient(client, { type: "error", sessionId, runId, sequence: ++sequence, message: "整理没有写出正文" });
        return;
      }
      try {
        await applyOrganizeResult(personId!, rawResponse, organizeLastAt);
      } catch (error) {
        // 手动整理失败也要留痕：否则界面上和「还没整理过」一样。
        await recordOrganizeOutcome(
          personId!,
          { at: new Date().toISOString(), status: "failed", message: (error as Error).message.slice(0, 200) || "整理失败" },
        ).catch(() => undefined);
        sendToClient(client, { type: "error", sessionId, runId, sequence: ++sequence, message: (error as Error).message });
        return;
      }
    }

    if (usage) await appendUsageRecord(usage);
    const summarize = (record: UsageRecord | undefined) => record ? {
      model: record.model,
      provider: record.provider,
      inputTokens: record.inputTokens,
      outputTokens: record.outputTokens,
      billingOutputTokens: record.billingOutputTokens,
      thinkingTokens: record.thinkingTokens,
      cachedReadTokens: record.cachedReadTokens,
      cachedWriteTokens: record.cachedWriteTokens,
      cost: record.cost,
    } : undefined;
    sendChatEvent({
      type: "chatEnd",
      fullResponse,
      usage: summarize(usage),
      contextUsage: summarize(contextUsage),
      tokenSpeed,
      ...(budget ? { budget } : {}),
    });
    logger.info(`Chat completed: ${(await loadSession(sessionId)).title}`);

    // 第一轮聊完才给会话起名：占位名（「新对话」）在列表里分不清谁是谁。
    // 与自动整理同一时机，都不 await —— 起名不该让用户多等一个模型往返。
    // 续写更长的历史时不重复起名：名字已经有的会话在 `autoTitleSession` 里就被挡掉了。
    if (!organizing && content.trim() && fullResponse.trim()) {
      const organizer = config;
      void autoTitleSession({
        sessionId,
        userText: content,
        assistantText: fullResponse,
        config: organizer,
        logger,
      }).then((title) => {
        // 起来之后立刻推给客户端：开着的列表和顶栏不用等下次拉取。
        if (title) sendChatEvent({ type: "sessionTitle", title });
      }).catch(() => undefined);
    }

    // 阶段 4：这一轮回复已经推送完，才让后台整理跑起来。
    // 不 await —— 自动整理会再调一次模型，绝不能让用户等它。
    if (personId && !organizing && content.trim()) {
      void scheduleAutoOrganize(personId, config, logger);
    }
  } catch (error) {
    logger.error(`Chat processing error: ${(error as Error).message}`);
    sendToClient(client, { type: "error", sessionId, runId, sequence: ++sequence, message: `Chat failed: ${(error as Error).message}` });
  } finally {
    if (activeChats.get(sessionId)?.runId === runId) activeChats.delete(sessionId);
    if (manualOrganizePerson) markManualOrganize(manualOrganizePerson, false);
  }
}

/**
 * 重新生成一条回答。
 *
 * 流程刻意和 `processChatMessage` 分开，而不是给它加个开关：
 * 那边一整套「人物原文落盘 / 提到谁 / 整理」的入口逻辑在重做一次回答时
 * 全都不该再跑一遍（同一句话会被记两次原文、第二次还会重新算提到的人）。
 * 这里只做三件事：截断到这条回答之前、拿那条提问再问一次、照常推流。
 *
 * 用户消息**不重新写入**（`reuseUserMessage`），所以气泡不会变成两条。
 */
export async function regenerateMessage(options: {
  client: Client;
  sessionId: string;
  messageId: string;
  provider: ProviderName;
  model: string;
  thinkingEffort?: string;
  pendingPermissions: Map<string, { resolve: (allowed: boolean) => void; sessionId: string }>;
  config: Config;
  logger: ReturnType<typeof getLogger>;
}): Promise<void> {
  const { client, sessionId, messageId, provider, model, thinkingEffort, pendingPermissions, config, logger } = options;

  cancelChat(sessionId, pendingPermissions);
  const prepared = await prepareRegenerate(sessionId, messageId).catch(() => null);
  if (!prepared) {
    sendToClient(client, { type: "error", sessionId, message: "这条回答已经不在了，或它前面没有提问" });
    return;
  }

  const runId = randomUUID();
  const controller = new AbortController();
  activeChats.set(sessionId, { controller, runId });
  let sequence = 0;
  const sendChatEvent = <T extends { type: string }>(event: T): void => {
    sendToClient(client, { ...event, sessionId, runId, sequence: ++sequence } as Parameters<typeof sendToClient>[1]);
  };

  const prompt = prepared.prompt;
  const promptText = extractTextContent(prompt.content);
  // 回放同一条提问：内容照旧（含当时附带的图片与文件预览）。
  const llmUserContent = prompt.content ?? promptText;

  try {
    sendChatEvent({ type: "chatStart", userMessageId: prompt.id });
    let fullResponse = "";
    let usage: UsageRecord | undefined;
    let contextUsage: UsageRecord | undefined;
    let budget: ContextBudgetReport | undefined;
    let tokenSpeed: TokenSpeedSnapshot | undefined;

    for await (const result of chatStream(sessionId, llmUserContent, config, {
      provider,
      model,
      thinkingEffort,
      userMessageId: prompt.id,
      reuseUserMessage: true,
      // 与「发送」用同一套：重新生成时模型可能要再查一次提到的人或人物近况。
      // 原来这里只给全局会话挂了 overview，人物会话重生成连 summary 都没有。
      extraTools: extraToolsForSession(prepared.session.personId, config),
      signal: controller.signal,
      onToolCall: (name, input, callId) => sendChatEvent({ type: "toolCall", name, input, callId }),
      onToolResult: (name, content, isError, callId) =>
        sendChatEvent({ type: "toolResult", name, content, isError, callId }),
      onLoopProgress: (progress) =>
        sendChatEvent({ type: "loopProgress", round: progress.round, toolCalls: progress.toolCalls, maxToolCalls: progress.maxToolCalls }),
      checkPermission: async (toolName, input) => {
        if (client.writePermOpen) return true;
        const risk = classifyToolRisk(toolName, input, config.fs?.confirm ?? "session");
        const key = sessionGrantKey(toolName, input);
        const grants = (client.grants ??= new Set<string>());
        if (!needsConfirmation(risk, grants, key)) return true;
        const requestId = randomUUID();
        sendChatEvent({
          type: "toolPermissionRequest",
          requestId,
          toolName,
          risk,
          details: buildPermissionDetails(toolName, input),
        });
        const allowed = await new Promise<boolean>((resolve) =>
          pendingPermissions.set(requestId, { resolve, sessionId }));
        if (allowed && risk === "session") grants.add(key);
        return allowed;
      },
    })) {
      if (result.done) {
        if (result.cancelled) {
          sendChatEvent({ type: "chatCancelled", fullResponse });
          return;
        }
        usage = result.usage;
        contextUsage = result.contextUsage;
        budget = result.budget;
        tokenSpeed = result.tokenSpeed;
        continue;
      }
      if (result.reasoning) sendChatEvent({ type: "chatReasoning", chunk: result.chunk });
      else if (result.tokenSpeed) sendChatEvent({ type: "chatSpeed", ...result.tokenSpeed });
      else {
        fullResponse += result.chunk;
        sendChatEvent({ type: "chatChunk", chunk: result.chunk });
      }
    }

    if (usage) await appendUsageRecord(usage);
    const summarize = (record: UsageRecord | undefined) => record ? {
      model: record.model,
      provider: record.provider,
      inputTokens: record.inputTokens,
      outputTokens: record.outputTokens,
      billingOutputTokens: record.billingOutputTokens,
      thinkingTokens: record.thinkingTokens,
      cachedReadTokens: record.cachedReadTokens,
      cachedWriteTokens: record.cachedWriteTokens,
      cost: record.cost,
    } : undefined;
    sendChatEvent({
      type: "chatEnd",
      fullResponse,
      usage: summarize(usage),
      contextUsage: summarize(contextUsage),
      tokenSpeed,
      ...(budget ? { budget } : {}),
    });
    logger.info(`Regenerated answer in ${sessionId}`);
  } catch (error) {
    logger.error(`Regenerate error: ${(error as Error).message}`);
    sendToClient(client, { type: "error", sessionId, runId, sequence: ++sequence, message: `重新生成失败：${(error as Error).message}` });
  } finally {
    if (activeChats.get(sessionId)?.runId === runId) activeChats.delete(sessionId);
  }
}
