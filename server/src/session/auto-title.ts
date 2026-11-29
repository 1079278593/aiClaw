/**
 * 按对话内容给会话起标题。
 *
 * 为什么要做：新建会话时只有一个占位名（人物会话是「新对话」），列表里
 * 连着三条「新对话」谁也分不清。主流做法是第一轮之后用模型概括一句，
 * 这里照做。
 *
 * 三条约束：
 * 1. **只在占位名上跑**。用户自己改过名字就不再动它——那是明确的意图。
 * 2. **不阻塞回复**。跑在 `chatEnd` 之后，和自动整理同一时机，失败只进日志。
 * 3. **不额外烧常规模型**。归档用 `compaction` 那套便宜的模型，和自动整理共用配置。
 */

import type { Config } from "../config/index.js";
import { getProviderCredential, resolveModelThinking } from "../config/index.js";
import { createProvider } from "../llm/index.js";
import type { LLMProvider } from "../llm/index.js";
import { loadSession, renameSession } from "../session/index.js";
import type { getLogger } from "../logger/index.js";

/** 只需要这两档：起名成功记一行 info，失败记一行 warn。 */
export type AutoTitleLogger = Pick<ReturnType<typeof getLogger>, "info" | "warn">;

/** 占位名的集合。命中这些才允许自动改名。 */
const PLACEHOLDER_TITLES = new Set(["新对话", "New Chat", "新对话", "Untitled"]);

/** 生成标题的超时。比回复短得多：这只是起个名字。 */
export const TITLE_REQUEST_TIMEOUT_MS = 20_000;

/** 标题长度上限。列表一行放得下的宽度，约 12 个汉字或 24 个字母。 */
export const TITLE_MAX_CHARS = 20;

const TITLE_INSTRUCTIONS = `根据下面这轮对话，给这次会话起一个标题。

要求：
- 只输出标题本身，不要引号、不要序号、不要「标题：」这类前缀。
- 不超过 ${TITLE_MAX_CHARS} 个字，越短越好。
- 说清这次聊的是什么事，不要写「关于…的讨论」这类空话。
- 用对话里的语言。中文对话就用中文。
- 不要写标点结尾。`;

/** 直接说「起个名字」的提示词，材料里只有一问一答。 */
export function buildTitleMaterials(userText: string, assistantText: string): string {
  const clip = (text: string, max: number) => {
    const trimmed = text.trim();
    return trimmed.length > max ? `${trimmed.slice(0, max)}…` : trimmed;
  };
  return [
    TITLE_INSTRUCTIONS,
    "",
    "用户：",
    clip(userText, 600) || "（空）",
    "",
    "助手：",
    clip(assistantText, 600) || "（空）",
  ].join("\n");
}

/** 清洗模型输出：去掉引号、书名号、前缀和多余标点。 */
export function cleanTitle(raw: string): string {
  let text = raw.trim();
  // 先剥包裹符号。模型常在引号外再留空格，所以每轮剥离后都要重新 trim，
  // 否则「  「标题」  」会剩下内侧的引号。
  for (let round = 0; round < 3; round += 1) {
    text = text
      .replace(/^["'“”‘’「」『』`]+/u, "")
      .replace(/["'“”‘’「」『』`]+$/u, "")
      .trim();
  }
  // 去掉「标题：」「标题是：」这类前缀。
  text = text.replace(/^标题\s*[：:是为]?\s*/u, "").trim();
  // 只取第一行：模型偶尔会多写一句解释。
  text = text.split(/\r?\n/)[0]?.trim() ?? "";
  // 结尾标点去掉。
  text = text.replace(/[。．.，,；;：:！!？?]+$/u, "").trim();
  return text.slice(0, TITLE_MAX_CHARS);
}

/** 是不是占位名。空串也算：老数据可能没有标题。 */
export function isPlaceholderTitle(title: string | undefined): boolean {
  const trimmed = title?.trim() ?? "";
  return trimmed === "" || PLACEHOLDER_TITLES.has(trimmed);
}

/** 测试注入点：避免联网。 */
export type TitleCompleter = (
  materials: string,
  config: Config,
  signal?: AbortSignal,
) => Promise<string>;

let completerOverride: TitleCompleter | undefined;

export function setTitleCompleter(completer: TitleCompleter | undefined): void {
  completerOverride = completer;
}

async function completeTitlePrompt(
  materials: string,
  config: Config,
  signal?: AbortSignal,
): Promise<string> {
  if (completerOverride) return completerOverride(materials, config, signal);
  const providerName = config.compaction.provider;
  const model = config.compaction.model;
  if (!providerName || !model) throw new Error("起标题用的模型没有配置");
  const credential = getProviderCredential(config, providerName);
  const provider: LLMProvider = createProvider(providerName);
  const thinking = resolveModelThinking(config, providerName, model, "off");
  const now = new Date().toISOString();
  const response = await provider.complete(credential.apiKey, [
    { id: "system", role: "system", content: materials, timestamp: now },
    // 材料全在 system 里，这里只做触发，避免重复计费体积。
    { id: "user", role: "user", content: "只输出标题。", timestamp: now },
  ], {
    model,
    baseUrl: credential.baseUrl,
    // 标题很短，给 64 足够；给多了只会让模型忍不住写解释。
    maxTokens: 64,
    thinkingEffort: thinking.level,
    thinkingParams: thinking.params,
    timeout: TITLE_REQUEST_TIMEOUT_MS,
    ...(signal ? { signal } : {}),
  });
  return cleanTitle(response.content ?? "");
}

/** 生成标题并清洗。注入的 completer 与真实模型走同一条清洗路径。 */
async function generateTitle(
  materials: string,
  config: Config,
): Promise<string> {
  return cleanTitle(await completeTitlePrompt(materials, config));
}

/**
 * 会话里已经有几轮问答。用来判断「是不是第一次起标题」。
 *
 * 只看 user/assistant 成对的消息，工具结果和系统块不算一轮。
 */
export function countRounds(session: { messages: Array<{ role: string }> }): number {
  return session.messages.filter((msg) => msg.role === "assistant").length;
}

/**
 * 第一轮之后自动起标题。失败静默：标题只是列表里的可读性，不值得报错。
 *
 * 只在会话目前的名字仍是占位名时改。用户在这几秒里手动改过名，就不覆盖。
 *
 * 只在**第一轮完成时**动手：第二轮之后再用单轮内容起名会偏，而那时
 * 要么已经有名字了，要么用户就是想让它是「新对话」。
 */
export async function autoTitleSession(options: {
  sessionId: string;
  userText: string;
  assistantText: string;
  config: Config;
  logger: AutoTitleLogger;
  /** 数据目录。必须和调用方创建会话时用的同一个，否则会去读全局目录。 */
  userDataDir?: string;
}): Promise<string | null> {
  const { sessionId, userText, assistantText, config, logger, userDataDir } = options;
  if (!userText.trim() || !assistantText.trim()) return null;
  try {
    const session = await loadSession(sessionId, userDataDir);
    if (!isPlaceholderTitle(session.title)) return null;
    // 已经有多轮：说明这轮不是开头，让它保持原样，不要用后半段内容概括。
    if (countRounds(session) > 1) return null;
    const title = await generateTitle(buildTitleMaterials(userText, assistantText), config);
    if (!title) return null;
    // 拿到标题后重读一次：生成期间用户可能刚改了名。
    const latest = await loadSession(sessionId, userDataDir);
    if (!isPlaceholderTitle(latest.title)) return null;
    await renameSession(sessionId, title, userDataDir);
    logger.info(`Auto titled session ${sessionId}: ${title}`);
    return title;
  } catch (error) {
    // 模型没配、超时、网络错都不影响对话本身。
    logger.warn(`Auto title failed for ${sessionId}: ${(error as Error).message}`);
    return null;
  }
}
