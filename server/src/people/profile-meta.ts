/**
 * `profile.md` 里「## 基本信息」那一段的解析与重写。
 *
 * ## 只有一个真相
 *
 * 人物事实全部存在 `profile.md`。`meta.json` 里没有它们——那里只放
 * 头像文件名、相册、整理游标这类**不是人物事实**的东西。
 *
 * 所以这里没有「同步」：那是两份数据才需要的东西。读的时候从档案解析出
 * 字段视图（`identityFromProfileMarkdown` / `factsFromBasicSection`），
 * 写的时候只改档案那一段（`updateBasicSection`）。任何一端改完，
 * 另一端下次读文件时看到的就是新值，因为读的就是同一个文件。
 *
 * ## 为什么这一段是「键值」而「资料」是「散文」
 *
 * 「基本信息」要能按字段取用（按生日查、按关系筛），所以写成 `- 名称：内容`；
 * 「资料」是要连贯读的叙述，所以是一段话。**这只是同一份事实的两种书写形态，
 * 不是两份数据。** 一个键写一行，还是写成句子，取决于怎么用它，不改变归属。
 */
import { readFile } from "node:fs/promises";
import path from "node:path";
import type { Person } from "./store.js";
import { BASIC_ITEMS, profileField, splitNameList } from "./profile.js";
import { resolvePersonDir } from "./store.js";

/** 固定槽位：`档案里的键 → Person 字段`。顺序即表单与阅读页的展示顺序。 */
const IDENTITY_FIELDS: Array<{ key: string; field: keyof Person }> = [
  { key: "关系", field: "relation" },
  { key: "所在", field: "location" },
  { key: "身份或工作", field: "role" },
  { key: "生日", field: "birthday" },
  { key: "联系方式", field: "contact" },
  { key: "如何认识", field: "howMet" },
];

/** 这些是固定槽位名，不能再用作自定义事实的 key。 */
const RESERVED_KEYS = new Set(BASIC_ITEMS as readonly string[]);

/**
 * 从档案解析出身份槽位。
 *
 * 只收集「有值」的项：档案里 `- 生日：` 空着表示这项还没填，而不是要清空一个
 * 不存在的值。返回值直接展开进 `Person`。
 */
export function identityFromProfileMarkdown(
  markdown: string,
): Partial<Record<"relation" | "location" | "role" | "birthday" | "contact" | "howMet", string>> {
  const out: Partial<Record<"relation" | "location" | "role" | "birthday" | "contact" | "howMet", string>> = {};
  for (const { key, field } of IDENTITY_FIELDS) {
    const value = profileField(markdown, key);
    if (value) out[field as keyof typeof out] = value;
  }
  return out;
}

/**
 * 从「## 基本信息」里抽自定义行，作为 `facts` 视图。
 *
 * 固定槽位不算 facts：它们已经有专门字段，重复记一份就等于同一件事两个来源。
 */
export function factsFromBasicSection(markdown: string): NonNullable<Person["facts"]> {
  const out: NonNullable<Person["facts"]> = [];
  const seen = new Set<string>();
  for (const [key, value] of parseBasicSection(markdown)) {
    if (RESERVED_KEYS.has(key) || seen.has(key)) continue;
    seen.add(key);
    out.push({ key, value });
    if (out.length >= 40) break;
  }
  return out;
}

export function namesFromProfileMarkdown(markdown: string): {
  name: string;
  nicknames: string[];
  shortNames: string[];
} {
  return {
    name: profileField(markdown, "称呼"),
    nicknames: splitNameList(profileField(markdown, "昵称")),
    shortNames: splitNameList(profileField(markdown, "简称")),
  };
}

/** 把「## 基本信息」拆成有序的键值对（同名键只留第一次）。 */
function parseBasicSection(markdown: string): Array<[string, string]> {
  const basics: Array<[string, string]> = [];
  const seen = new Set<string>();
  const block = basicBlock(markdown);
  if (!block) return basics;
  for (const line of block.split("\n")) {
    const item = /^-\s*([^：:]+)[：:]\s*(.*)$/.exec(line.trim());
    if (!item) continue;
    const key = item[1].trim();
    const value = item[2].trim();
    if (!key || !value || seen.has(key)) continue;
    seen.add(key);
    basics.push([key, value]);
  }
  return basics;
}

/** 取「## 基本信息」到下一个二级标题之间的正文（不含标题行）。 */
function basicBlock(markdown: string): string {
  const start = markdown.indexOf("## 基本信息");
  if (start === -1) return "";
  const after = markdown.slice(start);
  const next = after.search(/\n## (?!#)/);
  const block = next === -1 ? after : after.slice(0, next);
  return block.replace(/^## 基本信息[^\n]*\n?/, "");
}

/**
 * 按 `Person` 渲染「## 基本信息」整段。
 *
 * 固定槽位按 `BASIC_ITEMS` 的顺序，自定义项追加在后。两类都是
 * `- 名称：内容`，模型读到的是一段平铺的事实，不必区分来源。
 * 空槽位也写出来（`- 生日：`）：读的人能一眼看到「这一项有这个位置、还没填」。
 */
export function renderBasicSection(person: Person): string {
  const lines = [
    "## 基本信息",
    `- 称呼：${person.name}`,
    `- 昵称：${person.nicknames.join("、")}`,
    `- 简称：${person.shortNames.join("、")}`,
    ...IDENTITY_FIELDS.map(({ key, field }) => `- ${key}：${(person[field] as string | undefined) ?? ""}`),
  ];
  for (const fact of person.facts ?? []) {
    const key = fact.key.trim();
    const value = fact.value.trim();
    if (!key || !value || RESERVED_KEYS.has(key)) continue;
    lines.push(`- ${key}：${value}`);
  }
  return lines.join("\n");
}

/**
 * 把 `next` 写回档案。
 *
 * 这是**唯一**修改基本信息的写入口：人点保存、模型用 write/edit 工具、
 * 整理带 `<<<档案>>>`，最终都落到同一个 `profile.md`。
 * 改名时同时替换正文里未被手改过的旧名字（`replaceUneditedName`）。
 */
export async function updateBasicSection(
  id: string,
  previous: Person,
  next: Person,
  userDataDir?: string,
): Promise<void> {
  const file = path.join(resolvePersonDir(id, userDataDir), "profile.md");
  const markdown = await readFile(file, "utf-8");
  const renamed = next.name !== previous.name
    ? replaceUneditedNameInMarkdown(markdown, previous.name, next.name)
    : markdown;
  // 正文里可能还留着旧的结构，整段替换掉；其余栏目一个字不动。
  const { writeFileAtomic } = await import("../atomic.js");
  const text = replaceBasicSection(renamed, renderBasicSection(next));
  await writeFileAtomic(file, text.endsWith("\n") ? text : `${text}\n`);
  // 称呼、昵称、简称是对话匹配的键，改完要让内存索引跟上。
  const { refreshLabel } = await import("./labels.js");
  await refreshLabel(id, userDataDir);
}

/** 与 `profile.ts` 的 `replaceUneditedName` 同义，避免循环引用时重复 import。 */
function replaceUneditedNameInMarkdown(markdown: string, from: string, to: string): string {
  if (!from || from === to) return markdown;
  // 只替换「- 称呼：旧名」这一行之外正文里出现的旧名字；称呼行由下面整段重渲染接管。
  const lines = markdown.split("\n");
  return lines
    .map((line) => {
      if (/^-\s*称呼[：:]/.test(line.trim())) return line;
      return line.split(from).join(to);
    })
    .join("\n");
}

export function replaceBasicSection(markdown: string, basicBlock: string): string {
  const start = markdown.indexOf("## 基本信息");
  if (start === -1) {
    const fm = markdown.match(/^\uFEFF?---\r?\n[\s\S]*?\r?\n---\r?\n?/);
    const head = fm ? fm[0] : "";
    const rest = fm ? markdown.slice(fm[0].length) : markdown;
    return `${head}${basicBlock}\n\n${rest.trimStart()}`;
  }
  const afterStart = markdown.slice(start);
  const nextHeading = afterStart.search(/\n## (?!#)/);
  const end = nextHeading === -1 ? markdown.length : start + nextHeading;
  const tail = markdown.slice(end);
  return `${markdown.slice(0, start)}${basicBlock}${tail.startsWith("\n") ? "" : "\n"}${tail}`;
}

/** 校验 facts：键长、条数、去重。 */
export function normalizeFacts(raw: unknown): Person["facts"] {
  if (!Array.isArray(raw)) return [];
  const out: Person["facts"] = [];
  const seen = new Set<string>();
  for (const item of raw) {
    if (!item || typeof item !== "object") continue;
    const key = `${(item as { key?: unknown }).key ?? ""}`.trim();
    const value = `${(item as { value?: unknown }).value ?? ""}`.trim();
    if (!key || !value) continue;
    if (key.length > 12) continue;
    if (RESERVED_KEYS.has(key)) continue;
    if (seen.has(key)) continue;
    seen.add(key);
    out.push({ key, value });
    if (out.length >= 40) break;
  }
  return out;
}
