/**
 * 「人—人」的边表。
 *
 * 一条边就是两个人之间的一行：类型 + 一句说明。存数据目录下的
 * `people/links.json`，不进任何人的 `meta.json`——`savePerson` 会整文件重写 meta，
 * 边放进去就会被抹掉；而且按 id 查边本来就是跨人的查询。
 *
 * 两端没有主次：写入时按 id 字符串排序，保证 A—B 与 B—A 是同一行。
 * 同一对人物只留一条边，改类型就是改这一行。
 */

import { randomBytes } from "node:crypto";
import { readFile } from "node:fs/promises";
import path from "node:path";
import { writeFileAtomic } from "../atomic.js";
import { getPaths } from "../config/paths.js";

/**
 * 边表自己的错误类型。
 *
 * 不复用 `store.ts` 的 `PeopleError`：`deletePerson` 要反过来调用本模块清边，
 * 静态互相 import 会形成模块环。路由那边按「有 statusCode 的错误」统一处理。
 */
export class PersonLinkError extends Error {
  constructor(message: string, readonly statusCode: number = 400) {
    super(message);
  }
}

export const PERSON_LINK_TYPES = [
  "家人",
  "伴侣",
  "朋友",
  "同事",
  "同学",
  "邻居",
  "合作",
] as const;

export type PersonLinkType = (typeof PERSON_LINK_TYPES)[number];

export type PersonLink = {
  id: string;
  /** 两个人物 id，按字符串排序后存入，小的在前。 */
  personIdA: string;
  personIdB: string;
  relationType: PersonLinkType;
  /** 一句说明，最长 80 字。 */
  note?: string;
  createdAt: string;
  updatedAt: string;
};

export const MAX_LINKS = 300;
export const MAX_LINK_NOTE = 80;

const ID_RE = /^[A-Za-z0-9]+$/;

type LinksFile = { links: PersonLink[] };

function linksFile(userDataDir?: string): string {
  return path.join(getPaths(userDataDir).people, "links.json");
}

function isLinkType(value: string): value is PersonLinkType {
  return (PERSON_LINK_TYPES as readonly string[]).includes(value);
}

function cleanNote(value: unknown): string | undefined {
  const text = `${value ?? ""}`.trim();
  if (!text) return undefined;
  const chars = [...text];
  return chars.length > MAX_LINK_NOTE ? chars.slice(0, MAX_LINK_NOTE).join("") : text;
}

/** 规范化一条边。格式非法返回 `undefined`，由调用方丢弃。 */
export function normalizeLink(raw: unknown, now = new Date().toISOString()): PersonLink | undefined {
  if (!raw || typeof raw !== "object") return undefined;
  const record = raw as Record<string, unknown>;
  const a = `${record.personIdA ?? ""}`.trim();
  const b = `${record.personIdB ?? ""}`.trim();
  if (!ID_RE.test(a) || !ID_RE.test(b) || a === b) return undefined;
  const relationType = `${record.relationType ?? ""}`.trim();
  if (!isLinkType(relationType)) return undefined;
  const [low, high] = a < b ? [a, b] : [b, a];
  const id = `${record.id ?? ""}`.trim();
  const createdAt = `${record.createdAt ?? ""}`.trim() || now;
  const updatedAt = `${record.updatedAt ?? ""}`.trim() || createdAt;
  const note = cleanNote(record.note);
  return {
    id: id || newLinkId(),
    personIdA: low,
    personIdB: high,
    relationType,
    ...(note ? { note } : {}),
    createdAt,
    updatedAt,
  };
}

/**
 * 整表规范化：丢非法项，并保证「同一对人物只有一条」（后写的覆盖）。
 * 顺序即写入顺序，所以后面的会覆盖前面的。
 *
 * 这里**不做上限截断**：读进来的文件如果已经超了，丢掉几条等于静默删数据。
 * 上限在写入路径上卡（`upsertLink` 拒绝新增），见 `MAX_LINKS`。
 */
export function normalizeLinks(raw: unknown, now = new Date().toISOString()): PersonLink[] {
  if (!Array.isArray(raw)) return [];
  const byPair = new Map<string, PersonLink>();
  for (const item of raw) {
    const link = normalizeLink(item, now);
    if (!link) continue;
    byPair.set(`${link.personIdA}\u0000${link.personIdB}`, link);
  }
  return [...byPair.values()];
}

function newLinkId(): string {
  const stamp = new Date().toISOString().replace(/[-:]/g, "").replace(/\.\d{3}Z$/, "Z");
  const alphabet = "abcdefghijklmnopqrstuvwxyz0123456789";
  let suffix = "";
  for (const byte of randomBytes(6)) suffix += alphabet[byte % alphabet.length];
  return `${stamp}${suffix}`;
}

// 整表「读—改—写」串行：两个请求同时改不同的人时，不排队就会互相覆盖最后一行。
let linksChain: Promise<void> = Promise.resolve();

function withLinksLock<T>(fn: () => Promise<T>): Promise<T> {
  const run = linksChain.then(fn, fn);
  linksChain = run.then(() => undefined, () => undefined);
  return run;
}

async function readLinksFile(userDataDir?: string): Promise<PersonLink[]> {
  let raw: string;
  try {
    raw = await readFile(linksFile(userDataDir), "utf-8");
  } catch (error) {
    if ((error as NodeJS.ErrnoException).code === "ENOENT") return [];
    throw error;
  }
  try {
    const parsed = JSON.parse(raw) as LinksFile;
    return normalizeLinks(parsed?.links);
  } catch {
    // 坏文件当空表：宁可少几条边，也不要让整个关系卡打不开。
    return [];
  }
}

async function writeLinksFile(links: PersonLink[], userDataDir?: string): Promise<void> {
  const body: LinksFile = { links };
  await writeFileAtomic(linksFile(userDataDir), `${JSON.stringify(body, null, 2)}\n`);
}

/** 全表。人物页与对话注入共用这一个读入口。 */
export async function listLinks(userDataDir?: string): Promise<PersonLink[]> {
  return readLinksFile(userDataDir);
}

/** 经过一个人（两端任一）的边。 */
export async function linksTouching(personId: string, userDataDir?: string): Promise<PersonLink[]> {
  return (await readLinksFile(userDataDir)).filter(
    (link) => link.personIdA === personId || link.personIdB === personId,
  );
}

/** 两个人之间那一条。 */
export async function findLinkBetween(
  a: string,
  b: string,
  userDataDir?: string,
): Promise<PersonLink | undefined> {
  if (!ID_RE.test(a) || !ID_RE.test(b) || a === b) return undefined;
  const [low, high] = a < b ? [a, b] : [b, a];
  return (await readLinksFile(userDataDir)).find(
    (link) => link.personIdA === low && link.personIdB === high,
  );
}

export function linkTouches(link: PersonLink, personId: string): boolean {
  return link.personIdA === personId || link.personIdB === personId;
}

export function otherEnd(link: PersonLink, personId: string): string {
  return link.personIdA === personId ? link.personIdB : link.personIdA;
}

/**
 * 建一条或更新一条：同一对人物已存在就覆盖类型、note 与 `updatedAt`。
 * `at` 允许调用方传入（测试里需要确定性时间）。
 */
export async function upsertLink(
  input: { personIdA: string; personIdB: string; relationType: string; note?: string },
  userDataDir?: string,
  at = new Date().toISOString(),
): Promise<PersonLink> {
  const candidate = normalizeLink(
    {
      personIdA: input.personIdA,
      personIdB: input.personIdB,
      relationType: input.relationType,
      note: input.note,
      createdAt: at,
      updatedAt: at,
    },
    at,
  );
  if (!candidate) throw new PersonLinkError("关系格式不对", 400);
  return withLinksLock(async () => {
    const links = await readLinksFile(userDataDir);
    const index = links.findIndex(
      (link) => link.personIdA === candidate.personIdA && link.personIdB === candidate.personIdB,
    );
    let saved: PersonLink;
    if (index >= 0) {
      // 整条重建，不 delete 字段：`note` 被清空时就该消失。
      saved = {
        id: links[index].id,
        personIdA: candidate.personIdA,
        personIdB: candidate.personIdB,
        relationType: candidate.relationType,
        ...(candidate.note ? { note: candidate.note } : {}),
        createdAt: links[index].createdAt,
        updatedAt: at,
      };
      links[index] = saved;
    } else {
      if (links.length >= MAX_LINKS) throw new PersonLinkError(`关系最多 ${MAX_LINKS} 条`, 400);
      saved = { ...candidate, createdAt: at, updatedAt: at };
      links.push(saved);
    }
    await writeLinksFile(links, userDataDir);
    return saved;
  });
}

/** 删掉两个人之间那一条。不存在返回 `undefined`。 */
export async function deleteLinkBetween(
  a: string,
  b: string,
  userDataDir?: string,
): Promise<PersonLink | undefined> {
  if (!ID_RE.test(a) || !ID_RE.test(b) || a === b) return undefined;
  const [low, high] = a < b ? [a, b] : [b, a];
  return withLinksLock(async () => {
    const links = await readLinksFile(userDataDir);
    const index = links.findIndex((link) => link.personIdA === low && link.personIdB === high);
    if (index < 0) return undefined;
    const [removed] = links.splice(index, 1);
    await writeLinksFile(links, userDataDir);
    return removed;
  });
}

/**
 * 删人之后清边。删掉任一端等于 `personId` 的所有行。
 * 返回被清掉的条数，便于测试与日志。
 */
export async function removeLinksWithPerson(personId: string, userDataDir?: string): Promise<number> {
  return withLinksLock(async () => {
    const links = await readLinksFile(userDataDir);
    const kept = links.filter((link) => !linkTouches(link, personId));
    const removed = links.length - kept.length;
    if (removed > 0) await writeLinksFile(kept, userDataDir);
    return removed;
  });
}
