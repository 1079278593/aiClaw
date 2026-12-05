/**
 * 只读工具：`get_person_summary(personId)`。
 *
 * ## 为什么是工具，不是首包
 *
 * 首包里只放「这一轮点名的人」的短卡片（名字、和我的关系、一句边说明）。
 * 想知道这个人做什么工作、我们怎么认识的、我怎么看他，就要读档案正文。
 * 但绝大多数对话根本用不上——每轮硬塞进系统提示是白烧 token，而且会
 * 挤掉真正该看的历史。
 *
 * 所以做成按需调用：模型自己判断要不要展开，调用过程在对话里可见
 * （`toolCall` / `toolResult` 事件），人能看到它在查谁。
 *
 * ## 为什么包含二度关系
 *
 * 阶段 1 明确不注入「B 还认识谁」，因为跟 A 聊天时把「B 和 C 是伴侣」
 * 放进系统提示是隐蔽的隐私泄漏。走工具时这条结果出现在用户可见的一轮里，
 * 人当场就能看到模型拿走了什么。
 */

import type { ToolDefinition } from "../tools/types.js";
import { getPersonRecord, resolvePersonDir } from "./store.js";
import { findLinkBetween, linksTouching, otherEnd, type PersonLink } from "./links.js";
import { loadSession } from "../session/index.js";
import path from "node:path";
import { readFile } from "node:fs/promises";

/** 档案正文最多给这么多字，够模型判断要不要再分段读全文。 */
export const SUMMARY_PROFILE_LIMIT = 400;

type GetPersonSummaryInput = { personId: string };

/** 一条边的可读形式。名字读不到就用 id，不因此少一行。 */
function formatLink(link: PersonLink, peerName: string, viewerId: string): string {
  const note = link.note?.trim();
  const base = `${link.relationType}：${peerName || otherEnd(link, viewerId)}`;
  return note ? `${base}（${note}）` : base;
}

/**
 * 拼这个人的摘要。
 *
 * 导出给测试用：这里拼什么，模型就只看到什么，值得逐字断言。
 */
export async function buildPersonSummary(
  personId: string,
  options: { currentPersonId?: string; userDataDir?: string } = {},
): Promise<string> {
  const { person, profile } = await getPersonRecord(personId, options.userDataDir);
  const lines: string[] = [];

  lines.push(`称呼：${person.name || "（未命名）"}`);
  const relation = person.relation?.trim();
  if (relation) lines.push(`和我的关系：${relation}`);
  const role = person.role?.trim();
  if (role) lines.push(`身份或工作：${role}`);

  // 与当前人的那一条单独先给：它回答「这两个人彼此是谁」，最常被问到。
  if (options.currentPersonId && options.currentPersonId !== personId) {
    const link = await findLinkBetween(options.currentPersonId, personId, options.userDataDir);
    if (link) {
      let viewerName = options.currentPersonId;
      try {
        viewerName = (await getPersonRecord(options.currentPersonId, options.userDataDir)).person.name || viewerName;
      } catch {
        // 读不到就用 id。
      }
      const note = link.note?.trim();
      lines.push(
        `与当前人（${viewerName}）：${link.relationType}${note ? `。${note}` : ""}`,
      );
    }
  }

  // 档案正文：去掉版本头和「## 基本信息」那一段。
  // 基本信息的字段上面已经按语义给了（关系、身份），再贴一遍是同一件事两份。
  const body = stripBasicSection(profile).trim();
  if (body) {
    const chars = [...body];
    lines.push(
      "",
      chars.length > SUMMARY_PROFILE_LIMIT
        ? `档案正文（前 ${SUMMARY_PROFILE_LIMIT} 字，全文用 read 读 people/${personId}/profile.md）：\n${chars.slice(0, SUMMARY_PROFILE_LIMIT).join("")}…`
        : `档案正文：\n${body}`,
    );
  }

  // 二度关系：只在这一轮被显式调用时给出，不进首包。
  const links = await linksTouching(personId, options.userDataDir);
  const peers = links.filter((link) => otherEnd(link, personId) !== options.currentPersonId);
  if (peers.length) {
    const named: string[] = [];
    for (const link of peers) {
      const peerId = otherEnd(link, personId);
      let peerName = peerId;
      try {
        peerName = (await getPersonRecord(peerId, options.userDataDir)).person.name || peerId;
      } catch {
        // 另一端已被删：边会在删人时清掉，这里只是兜底。
      }
      named.push(`- ${formatLink(link, peerName, personId)}`);
    }
    if (named.length) lines.push("", "他/她的其它关系：", ...named);
  }

  return lines.join("\n");
}

/** 去掉 `## 基本信息` 整段（含标题），其余栏目原样保留。 */
export function stripBasicSection(markdown: string): string {
  const start = markdown.indexOf("## 基本信息");
  if (start === -1) return markdown.replace(/^\uFEFF?---\r?\n[\s\S]*?\r?\n---\r?\n?/, "").trim();
  const after = markdown.slice(start);
  const next = after.search(/\n## (?!#)/);
  const rest = next === -1 ? "" : after.slice(next + 1);
  const head = markdown.slice(0, start);
  return `${head}${rest}`.replace(/^\uFEFF?---\r?\n[\s\S]*?\r?\n---\r?\n?/, "").trim();
}

/**
 * 工具本身。
 *
 * 不给 `policy`：它只读，而且只用 `store` 的读入口，不经文件工具，
 * 所以不需要走 `assertFsAccess`——路径里的 id 一律过 `resolvePersonDir`
 * 的格式校验，读不到别的东西。
 */
export function createGetPersonSummaryTool(): ToolDefinition<GetPersonSummaryInput> {
  return {
    name: "get_person_summary",
    description:
      "读取另一位人物的简介：称呼、和我的关系、身份、档案正文前 400 字，以及他/她的其它关系。"
      + "只在人物对话里可用。需要更多正文时用 read 读 people/<id>/profile.md；"
      + "摘要与原文分别在他的 digest.md 与 entries.jsonl。"
      + "只有在确实需要了解这个人的背景时才调用，不要每个名字都查一遍。",
    inputSchema: {
      type: "object",
      properties: {
        personId: {
          type: "string",
          description: "人物 id（不是称呼）。首包里的「这句话提到的人」会给出名字，id 可以用 list 或对话里已有的 id。",
        },
      },
      required: ["personId"],
    },
    async execute(input, context) {
      const personId = `${input.personId ?? ""}`.trim();
      if (!/^[A-Za-z0-9]+$/.test(personId)) {
        return { content: "personId 格式不对：只能是字母和数字。", isError: true };
      }
      try {
        // 当前人是「正在聊的那一位」，用它来标出「与当前人」那一条边。
        // 读会话失败不致命：只少一行，不影响摘要本身。
        const currentPersonId = context?.sessionId
          ? (await loadSession(context.sessionId).catch(() => null))?.personId
          : undefined;
        const text = await buildPersonSummary(personId, { currentPersonId });
        return { content: text };
      } catch {
        return { content: `没有这个人物：${personId}`, isError: true };
      }
    },
  };
}

/** 供测试断言「工具读的是同一份文件」。 */
export async function readProfileFile(personId: string, userDataDir?: string): Promise<string> {
  return readFile(path.join(resolvePersonDir(personId, userDataDir), "profile.md"), "utf-8");
}
