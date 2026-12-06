import type { WebSocket } from "ws";
import type { ProviderName } from "../config/index.js";
import type { TokenSpeedSnapshot } from "../chat/speed.js";
import type { ContextBudgetReport } from "../chat/context-budget.js";
import type { NormalizedUsage } from "../llm/types.js";
import type { Message } from "../types/index.js";

export type Client = {
  ws: WebSocket;
  sessionId?: string;
  isAlive: boolean;
  writePermOpen: boolean;
  /** 已放行的「会话内一次授权」key（plan §3.5）。 */
  grants?: Set<string>;
  tenantId?: string;
};

export type ClientMessage =
  | { type: "ping" }
  | { type: "auth"; token: string }
  | { type: "joinSession"; sessionId: string; requestId?: string }
  | {
      type: "chatMessage";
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
      /** 上一轮「这句话提到的人」选的是谁（阶段 2）。有值就直接用他，不再猜名字。 */
      focusPersonId?: string;
    }
  | { type: "toolPermissionResponse"; requestId: string; allowed: boolean }
  | { type: "setWritePermission"; enabled: boolean }
  /**
   * 重新生成某一条回答。
   *
   * 语义是「把这条回答连同它后面的内容删掉，用同一条提问再问一次」：
   * 用户消息原样保留（不再写一遍原文，也不新增一条气泡），所以和「重发」
   * 是两件事——重发会产生两条一样的提问。
   */
  | {
      type: "regenerateMessage";
      sessionId: string;
      /** 要重做的那条 assistant 消息 id。 */
      messageId: string;
      provider: ProviderName;
      model: string;
      thinkingEffort?: string;
    }
  | { type: "cancelChat"; sessionId: string };

export type UsageSummary = NormalizedUsage & {
  model: string;
  provider: string;
  cost: number;
};

export type ServerMessage =
  | { type: "connected"; message: string }
  | { type: "pong" }
  | {
      type: "sessionLoaded";
      requestId?: string;
      session: {
        id: string;
        title: string;
        messages: Message[];
        lastProvider?: string;
        lastModel?: string;
        lastThinkingEffort?: string;
        /** 本会话勾选的领域，最多 2 个。下发白名单，漏了界面上看不到（plan_experts §4）。 */
        experts?: string[];
      };
    }
  | { type: "chatStart"; sessionId: string; runId: string; sequence: number; userMessageId?: string }
  | { type: "chatChunk"; sessionId: string; runId: string; sequence: number; chunk: string }
  | { type: "chatReasoning"; sessionId: string; runId: string; sequence: number; chunk: string }
  | {
      type: "chatEnd";
      sessionId: string;
      runId: string;
      sequence: number;
      fullResponse: string;
      usage?: UsageSummary;
      contextUsage?: UsageSummary;
      tokenSpeed?: TokenSpeedSnapshot;
      /** 上下文预算占比报表（§6.5）。飞行前估算值，UI 可与实际 prompt_tokens 对照。 */
      budget?: ContextBudgetReport;
    }
  | {
      type: "chatSpeed";
      sessionId: string;
      runId: string;
      sequence: number;
      tokensPerSecond: number;
      totalTokens: number;
      elapsedMs: number;
      ts: number;
    }
  | { type: "chatCancelled"; sessionId: string; runId: string; sequence: number; fullResponse: string }
  /// 第一轮之后自动起的标题。客户端据此就地更新列表与顶栏，不必重新拉取。
  /// 也用于别处（如手动改名）广播：收到就覆盖本地那份。
  | { type: "sessionTitle"; sessionId: string; runId?: string; sequence?: number; title: string }
  /**
   * 这句话点名了多个人，需要人指定是哪一个（阶段 2，见 plan_people_links §7）。
   *
   * 与 `toolPermissionRequest` 刻意分开：那是「工具要不要授权」，
   * 复用它会让界面混进两件性质不同的事（拒绝授权 = 不执行；不选人 = 只是不注入）。
   * 这一轮已经照常回答，选或不选都不阻塞生成。
   */
  | {
      type: "personMentionChoice";
      sessionId: string;
      runId: string;
      sequence: number;
      /** 这一轮里出现的称呼，用于提示语。 */
      labels: string[];
      candidates: Array<{
        personId: string;
        name: string;
        relation: string;
        /** 与当前人有边时给出类型，空串表示没有边。 */
        linkType: string;
      }>;
    }
  | { type: "toolCall"; sessionId: string; runId: string; sequence: number; name: string; input: Record<string, unknown>; callId: string }
  | { type: "toolResult"; sessionId: string; runId: string; sequence: number; name: string; content: string; isError: boolean; callId: string }
  | { type: "loopProgress"; sessionId: string; runId: string; sequence: number; round: number; toolCalls: number; maxToolCalls: number }
  | { type: "toolPermissionRequest"; sessionId: string; runId: string; sequence: number; requestId: string; toolName: string; risk?: "safe" | "session" | "always"; details: Record<string, string> }
  | { type: "error"; message: string; sessionId?: string; runId?: string; sequence?: number };
