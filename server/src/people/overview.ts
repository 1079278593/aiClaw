/**
 * 全局会话按需使用的人物近况概览。
 *
 * 只返回有限字段和最近几条原文，避免把整个人物库首包注入每一轮。
 * 每条原文保留时间和说话人，模型据此区分事实、提议和既有判断。
 */

import type { ToolDefinition } from "../tools/types.js";
import { currentBody } from "./profile.js";
import { readFile } from "node:fs/promises";
import path from "node:path";
import { checkFsPolicy } from "../tools/fs-policy.js";
import type { FSPolicy } from "../config/schema.js";
import { getPaths } from "../config/paths.js";
import { listPeople, resolvePersonDir, readEntries, type Person, type PersonEntry } from "./store.js";

const MAX_PEOPLE = 24;
const MAX_ENTRY_CHARS = 360;
const MAX_CURRENT_CHARS = 1_500;

function entryLine(entry: PersonEntry): string {
  const labels = { me: "我", them: "对方" };
  const speaker = entry.kind === "note"
    ? "用户自述（可能含草稿或转述）"
    : entry.speaker ? labels[entry.speaker] : "未标注说话人";
  const text = entry.text.trim();
  // 结尾常是对前文的更正或“我还没发”；截断时保留两端。
  const half = MAX_ENTRY_CHARS / 2;
  const clipped = text.length > MAX_ENTRY_CHARS
    ? `${text.slice(0, half)}〔中段省略〕${text.slice(-half)}`
    : text;
  return `- [${entry.at} #${entry.id}] ${speaker}：${clipped}`;
}

async function personOverview(person: Person, repliesOnly: boolean, policy: FSPolicy): Promise<string> {
  const dir = resolvePersonDir(person.id);
  const currentPath = path.join(dir, "current.md");
  const showJudgment = !repliesOnly && checkFsPolicy(currentPath, "read", policy).allowed;
  const showEntries = checkFsPolicy(path.join(dir, "entries.jsonl"), "read", policy).allowed;
  const current = showJudgment ? await readFile(currentPath, "utf8").catch((error) => {
    if (error.code === "ENOENT") return "";
    throw error;
  }) : "";
  const records = showEntries ? await readEntries(person.id) : [];
  const entries = records.slice(repliesOnly ? -6 : -3);
  const lines = [
    `人物 id：${person.id}`,
    `称呼：${person.name || "（未命名）"}`,
    `关系：${person.relation || "（未填写）"}`,
  ];
  if (person.role) lines.push(`身份或工作：${person.role}`);
  const currentText = currentBody(current);
  if (currentText) {
    lines.push(`当前判断（需复核，不等于事实）：\n${currentText.slice(0, MAX_CURRENT_CHARS)}`);
  }
  if (entries.length) {
    lines.push("最近原文（时间为录入时间）：", ...entries.map(entryLine));
  } else {
    lines.push(showEntries ? "最近原文：无" : "最近原文：不可读取");
  }
  return lines.join("\n");
}

export function createGetPeopleOverviewTool(policy: FSPolicy): ToolDefinition {
  return {
    name: "get_people_overview",
    description:
      "按需读取人物近况，用于比较‘今天该和谁聊’、选择优先处理的关系或查找正在等待回复的事项。"
      + "只查待回复时传 repliesOnly=true，读最近六条记录。一般指导同时参考当前判断和最近三条记录。"
      + "只在用户要比较多人、安排联系顺序或判断今天是否需要联系时调用。"
      + "原文是证据，当前判断只是待复核摘要，不要把缺少时间、对象或确认状态的内容补成事实。",
    inputSchema: { type: "object", properties: {
      repliesOnly: { type: "boolean", description: "用户只想处理确实在等自己回复的消息时为 true。" },
    } },
    async execute(input) {
      if (!checkFsPolicy(getPaths().people, "read", policy).allowed) {
        return { content: "当前无法查看人物列表。", isError: true };
      }
      const repliesOnly = input.repliesOnly === true;
      const accessible = (await listPeople()).filter(person =>
        ["meta.json", "profile.md"].every(file =>
          checkFsPolicy(path.join(resolvePersonDir(person.id), file), "read", policy).allowed));
      const people = accessible
        .sort((left, right) => right.updatedAt.localeCompare(left.updatedAt))
        .slice(0, MAX_PEOPLE);
      const overviews = await Promise.all(people.map(async (person) => {
        try {
          return await personOverview(person, repliesOnly, policy);
        } catch {
          return `人物 id：${person.id}\n称呼：${person.name || "（未命名）"}\n读取近况失败`;
        }
      }));
      return {
        content: [
          `人物近况概览（可见 ${accessible.length} 人，本次列出 ${people.length} 人，仅覆盖每人最近几条记录）：`,
          "判定待回复时，找出对方具体问了什么、哪一方最后回应。活动临近、用户征求建议、旧草稿均不能单独证明有人在等。找不到依据就答‘当前记录中没有可确认的待回复’。只查待回复时不要另列主动联系建议。用户说都回过了就结束，不据此推断具体通知或行程细节。",
          ...overviews.map((text, index) => `\n### 人物 ${index + 1}\n${text}`),
        ].join("\n"),
      };
    },
  };
}
