/**
 * 人物「身份层」与 `profile.md` 里「## 基本信息」的同步。
 *
 * 身份字段以 `meta.json` 为准；档案里那一段只负责给整理/模型看同一份事实，
 * 人不改 markdown 里那几行也能在表单里维护关系、所在、身份。
 */
import { readFile } from "node:fs/promises";
import path from "node:path";
import type { Person } from "./store.js";
import { BASIC_ITEMS, EMPTY_PROFILE, profileField, profileWithName, splitNameList } from "./profile.js";
import { resolvePersonDir } from "./store.js";

export const IDENTITY_META_KEYS = ["relation", "location", "role"] as const;

export function renderBasicSection(person: Person): string {
  const nick = person.nicknames.length ? person.nicknames.join("、") : "";
  const short = person.shortNames.length ? person.shortNames.join("、") : "";
  const lines = [
    "## 基本信息",
    `- 称呼：${person.name}`,
    `- 昵称：${nick}`,
    `- 简称：${short}`,
    `- 关系：${person.relation ?? ""}`,
    `- 如何认识：${""}`,
    `- 身份或工作：${person.role ?? ""}`,
    `- 所在：${person.location ?? ""}`,
  ];
  // 「如何认识」仍从档案读，写回时保留原值（见 syncProfileBasics）。
  return lines.join("\n");
}

/** 从档案抽身份字段，用于旧数据迁进 meta。 */
export function identityFromProfileMarkdown(markdown: string): Pick<Person, "relation" | "location" | "role"> {
  return {
    relation: profileField(markdown, "关系"),
    location: profileField(markdown, "所在"),
    role: profileField(markdown, "身份或工作"),
  };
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

/**
 * 用 meta 里的身份覆盖 `profile.md` 的「## 基本信息」块，保留「如何认识」等行。
 */
export async function syncProfileBasics(id: string, person: Person, userDataDir?: string): Promise<void> {
  const file = path.join(resolvePersonDir(id, userDataDir), "profile.md");
  let markdown: string;
  try {
    markdown = await readFile(file, "utf-8");
  } catch {
    markdown = profileWithName(EMPTY_PROFILE, person.name);
  }
  const howMet = profileField(markdown, "如何认识");
  const nextBasic = renderBasicSection(person).replace(
    "- 如何认识：",
    `- 如何认识：${howMet}`,
  );
  const replaced = replaceBasicSection(markdown, nextBasic);
  const { writeFileAtomic } = await import("../atomic.js");
  await writeFileAtomic(file, replaced.endsWith("\n") ? replaced : `${replaced}\n`);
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
    if (seen.has(key)) continue;
    seen.add(key);
    out.push({ key, value });
    if (out.length >= 40) break;
  }
  return out;
}

export function basicsCompleteForOrganize(markdown: string): boolean {
  return BASIC_ITEMS.every((item) => new RegExp(`^- ${item}：`, "m").test(markdown));
}