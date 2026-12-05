import { randomBytes } from "node:crypto";
import { mkdir, open, readFile, readdir, rm } from "node:fs/promises";
import path from "node:path";
import { writeFileAtomic } from "../atomic.js";
import { getPaths } from "../config/paths.js";
import { forgetLabel, refreshLabel } from "./labels.js";
import {
  CURRENT_CHAR_LIMIT,
  EMPTY_CURRENT,
  EMPTY_DIGEST,
  EMPTY_PROFILE,
  LEGACY_PROFILE_HEADINGS,
  currentBody,
  namesFromProfile,
  profileHeadingsComplete,
  profileWithName,
  shrinksByHalf,
  stripVersionHeaderNoise,
  summaryAllowsCondense,
} from "./profile.js";

/** 一次整理的结局。`ok` 表示写进去了，`skipped` 表示模型没给出正文，`failed` 表示调用出错。 */
export type OrganizeStatus = "ok" | "skipped" | "failed";

/**
 * 「今天还要不要整理」的判据（plan_people_reply §4 成本）。
 *
 * 单独记这一份，而不是拿 `lastOrganize.at` 现算：
 * 1. 跳过（`skipped`）也算「今天跑过了」，但它的 `at` 是完成时刻，
 *    跨零点跑的那一趟会算到第二天去，用日期字段就没有这个歧义。
 * 2. 用户切到「每条消息都整理」再切回来，`daily` 仍应认得今天已经跑过。
 */
export type OrganizeWindow = {
  /** 北京时间日期（YYYY-MM-DD）。同一天只跑一轮自动整理。 */
  day: string;
};

/**
 * 最近一次整理的结果（自动与手动共用）。
 *
 * 为什么要留下这一份：自动整理跑在 `chatEnd` 之后，失败只进服务端日志，
 * 界面上表现成「当前判断一直不变」，人无从判断是还没跑完还是已经坏了。
 * `at` 是**完成这件事的时钟**，不是简报游标——游标可能因为今天没新原文而不动。
 */
export type OrganizeOutcome = {
  at: string;
  status: OrganizeStatus;
  /** 失败或跳过时的原因，界面直接显示。 */
  message?: string;
};

export type PersonFact = { key: string; value: string };

export type PersonPhoto = {
  id: string;
  file: string;
  note?: string;
};

/**
 * 一个人的人物卡。
 *
 * **字段来源只有一处：`meta.json` 里的这些值全部是从 `profile.md` 解析出来的视图。**
 * 它们不落盘，也不再和 `meta.json` 同步——见文件末尾 `personFile` 的说明。
 * 唯一例外是 `name` 的空档案兜底：新建时 profile.md 还没写名字的话，读 meta 的旧值。
 */
export type Person = {
  id: string;
  name: string;
  nicknames: string[];
  shortNames: string[];
  createdAt: string;
  updatedAt: string;
  /** 关系。来源：档案「## 基本信息」的 `- 关系：`。 */
  relation?: string;
  /** 所在。同上。 */
  location?: string;
  /** 身份或工作。同上。 */
  role?: string;
  /** 生日。自由文本，不强制日期格式（有人只记得月和日）。 */
  birthday?: string;
  /** 联系方式。自由文本，可能是手机、微信、邮箱，或一句「只在群里找他」。 */
  contact?: string;
  /** 怎么认识的。同上。 */
  howMet?: string;
  /** 自定义事实行（`- 猫：叫豆豆`），来源同档案里那一段。 */
  facts?: PersonFact[];
  /** `media/` 内头像文件名，通常为 `avatar.jpg`。**这一项确实只在 meta 里**：它不是人物事实，是文件引用。 */
  avatar?: string;
  /** 资料相册，文件在 `media/`。同样只在 meta。 */
  photos?: PersonPhoto[];
  organizedAt?: string;
  lastOrganize?: OrganizeOutcome;
  /** 最近一次自动整理算在哪一天。`daily` 节奏用它判断今天是否需要再跑。 */
  organizeWindow?: OrganizeWindow;
};

/** 列表/档案顶栏用的头像相对路径（相对数据根）。 */
export function personAvatarPath(person: Pick<Person, "id" | "avatar">): string | undefined {
  if (!person.avatar?.trim()) return undefined;
  return `people/${person.id}/media/${person.avatar}`;
}

export function personPhotoPath(personId: string, file: string): string {
  return `people/${personId}/media/${file}`;
}

/** API 下发：补上头像/照片的相对路径，便于 App 直接用 `/api/image`。 */
export type PersonPhotoClient = PersonPhoto & { path: string };

export type PersonClient = Person & {
  avatarPath: string | null;
  photos: PersonPhotoClient[];
};

export function personForClient(person: Person): PersonClient {
  return {
    ...person,
    avatarPath: personAvatarPath(person) ?? null,
    photos: (person.photos ?? []).map((photo) => ({
      ...photo,
      path: personPhotoPath(person.id, photo.file),
    })),
  };
}

export type PersonEntry = {
  id: string;
  at: string;
  kind: "line" | "note";
  speaker?: "me" | "them";
  text: string;
};

export class PeopleError extends Error {
  constructor(message: string, readonly statusCode: number) {
    super(message);
  }
}

function peopleRoot(userDataDir?: string): string {
  return getPaths(userDataDir).people;
}

function personDir(id: string, userDataDir?: string): string {
  if (!/^[A-Za-z0-9]+$/.test(id)) throw new PeopleError("文件不存在或已被删除", 404);
  const root = peopleRoot(userDataDir);
  const dir = path.join(root, id);
  if (!dir.startsWith(root + path.sep)) throw new PeopleError("文件不存在或已被删除", 404);
  return dir;
}

/** 供 media、profile-meta 等模块拼路径，规则与 store 内一致。 */
export function resolvePersonDir(id: string, userDataDir?: string): string {
  return personDir(id, userDataDir);
}

function newStamp(): string {
  return new Date().toISOString().replace(/[-:]/g, "").replace(/\.\d{3}Z$/, "Z");
}

function newId(): string {
  const alphabet = "abcdefghijklmnopqrstuvwxyz0123456789";
  let suffix = "";
  for (const byte of randomBytes(4)) suffix += alphabet[byte % alphabet.length];
  return newStamp() + suffix;
}

async function writeAtomic(file: string, content: string): Promise<void> {
  await writeFileAtomic(file, content);
}

function cleanOptional(value: string | undefined): string | undefined {
  const trimmed = value?.trim();
  return trimmed ? trimmed : undefined;
}

function readPhotos(raw: unknown): PersonPhoto[] {
  if (!Array.isArray(raw)) return [];
  const out: PersonPhoto[] = [];
  for (const item of raw) {
    if (!item || typeof item !== "object") continue;
    const record = item as Record<string, unknown>;
    const id = `${record.id ?? ""}`.trim();
    const file = `${record.file ?? ""}`.trim();
    if (!id || !file || !/^[A-Za-z0-9._-]+$/.test(file)) continue;
    const note = cleanOptional(`${record.note ?? ""}`);
    out.push(note ? { id, file, note } : { id, file });
  }
  return out;
}

/**
 * 写 `meta.json`。
 *
 * 这里**只写档案之外的东西**：id、时间戳、头像、相册、整理游标。
 * 称呼、昵称、关系、生日这些是人物事实，唯一真相在 `profile.md`——
 * 往这里再存一份就是第二个真相，必然要和档案打架。
 *
 * （旧版本确实存过，读的时候还会被档案覆盖。新写入不再产生这些字段，
 * 旧文件里残留的也不会被读，见 `readPerson`。）
 */
function personFile(person: Person): string {
  const data: Record<string, unknown> = {
    id: person.id,
    createdAt: person.createdAt,
    updatedAt: person.updatedAt,
  };
  if (cleanOptional(person.avatar)) data.avatar = person.avatar!.trim();
  if (person.photos?.length) data.photos = person.photos;
  if (person.organizedAt) data.organizedAt = person.organizedAt;
  if (person.lastOrganize) data.lastOrganize = person.lastOrganize;
  if (person.organizeWindow) data.organizeWindow = person.organizeWindow;
  return `${JSON.stringify(data, null, 2)}\n`;
}

function readOutcome(raw: unknown): OrganizeOutcome | undefined {
  if (!raw || typeof raw !== "object") return undefined;
  const record = raw as Record<string, unknown>;
  const status = record.status;
  if (status !== "ok" && status !== "skipped" && status !== "failed") return undefined;
  if (typeof record.at !== "string") return undefined;
  return {
    at: record.at,
    status,
    ...(typeof record.message === "string" && record.message ? { message: record.message } : {}),
  };
}

function readWindow(raw: unknown): OrganizeWindow | undefined {
  if (!raw || typeof raw !== "object") return undefined;
  const day = (raw as Record<string, unknown>).day;
  if (typeof day !== "string" || !/^\d{4}-\d{2}-\d{2}$/.test(day)) return undefined;
  return { day };
}

/**
 * 读一个人。
 *
 * 人物事实（称呼、昵称、关系、生日、facts……）**只从 `profile.md` 解析**，
 * `meta.json` 只贡献档案之外的东西（头像、相册、整理游标、时间戳）。
 *
 * 旧库里 meta 也存过这些字段，这里不再读它们：读两处就等于两个真相，
 * 迟早出现「档案写的是 A、界面显示的是 B」。旧字段在下次写 meta 时自然消失，
 * 不需要迁移代码。
 */
export async function readPerson(id: string, userDataDir?: string): Promise<Person> {
  const dir = personDir(id, userDataDir);
  let raw: {
    id?: string;
    createdAt?: string;
    updatedAt?: string;
    avatar?: unknown;
    photos?: unknown;
    organizedAt?: string;
    lastOrganize?: unknown;
    organizeWindow?: unknown;
  };
  try {
    raw = JSON.parse(await readFile(path.join(dir, "meta.json"), "utf-8"));
  } catch (error) {
    if ((error as NodeJS.ErrnoException).code === "ENOENT") throw new PeopleError("文件不存在或已被删除", 404);
    throw error;
  }
  const lastOrganize = readOutcome(raw.lastOrganize);
  const organizeWindow = readWindow(raw.organizeWindow);

  // 档案是唯一真相。读不到（刚建一半、被删）时退回空档案，界面显示「未命名」。
  let markdown = "";
  try {
    markdown = await readFile(path.join(dir, "profile.md"), "utf-8");
  } catch {
    // 没有档案：下面的解析会给出空值，调用方按「未填写」渲染。
  }
  const { identityFromProfileMarkdown, factsFromBasicSection, namesFromProfileMarkdown } = await import(
    "./profile-meta.js"
  );
  const names = namesFromProfileMarkdown(markdown);
  const identity = identityFromProfileMarkdown(markdown);
  const facts = factsFromBasicSection(markdown);

  return {
    id: raw.id ?? id,
    name: names.name,
    nicknames: names.nicknames,
    shortNames: names.shortNames,
    createdAt: raw.createdAt ?? "",
    updatedAt: raw.updatedAt ?? "",
    ...identity,
    ...(cleanOptional(raw.avatar as string) ? { avatar: (raw.avatar as string).trim() } : {}),
    facts,
    photos: readPhotos(raw.photos),
    ...(raw.organizedAt ? { organizedAt: raw.organizedAt } : {}),
    ...(lastOrganize ? { lastOrganize } : {}),
    ...(organizeWindow ? { organizeWindow } : {}),
  };
}

export async function savePerson(person: Person, userDataDir?: string): Promise<void> {
  await writeAtomic(path.join(personDir(person.id, userDataDir), "meta.json"), personFile(person));
}

/**
 * 只更新 `updatedAt`。
 *
 * `meta.json` 现在不存人物事实，所以「改了资料」这件事本身在 meta 里没有痕迹；
 * 但列表排序、缓存失效还要看这个时间，所以改完档案补一下时间戳。
 */
export async function touchPerson(id: string, userDataDir?: string): Promise<void> {
  const person = await readPerson(id, userDataDir);
  await savePerson({ ...person, updatedAt: new Date().toISOString() }, userDataDir);
}

/**
 * 同一个人的资料写盘串行。
 *
 * `digest.md` 是「整篇读出 → 拼接 → 原子写回」，两条整理路径（自动与手动）同时进来
 * 必然丢一段；`meta.json` 的 `organizedAt` 也是这样被回退的。自动整理那边的
 * `inFlight` 只管得住自动侧，管不住手动「整理」，所以锁要放在 store 这一层。
 */
const personWriteChains = new Map<string, Promise<void>>();

export function withPersonLock<T>(id: string, fn: () => Promise<T>): Promise<T> {
  const previous = personWriteChains.get(id) ?? Promise.resolve();
  // 前一个写失败不能挡住后一个。
  const run = previous.then(() => fn(), () => fn());
  const tail = run.then(() => undefined, () => undefined);
  personWriteChains.set(id, tail);
  void tail.then(() => {
    // 队尾跑完就摘掉，别让长驻进程按人累积。
    if (personWriteChains.get(id) === tail) personWriteChains.delete(id);
  });
  return run;
}

/** 游标只前进：整理跑得久，期间别处可能已经推进过更远的位置。 */
function laterStamp(a: string | undefined, b: string): string {
  if (!a) return b;
  return Date.parse(a) >= Date.parse(b) ? a : b;
}

export function personLabels(person: Pick<Person, "name" | "nicknames" | "shortNames">): string[] {
  return [person.name, ...person.nicknames, ...person.shortNames].map((item) => item.trim()).filter(Boolean);
}

async function assertNamesFree(labels: string[], selfId: string | undefined, userDataDir?: string): Promise<void> {
  const wanted = new Set(labels.map((item) => item.trim()).filter(Boolean));
  if (wanted.size === 0) return;
  for (const person of await listPeople(userDataDir)) {
    if (person.id === selfId) continue;
    if (personLabels(person).some((label) => wanted.has(label))) {
      throw new PeopleError("已经有这个人", 400);
    }
  }
}

export async function listPeople(userDataDir?: string): Promise<Person[]> {
  let names: string[] = [];
  try {
    names = await readdir(peopleRoot(userDataDir));
  } catch (error) {
    if ((error as NodeJS.ErrnoException).code === "ENOENT") return [];
    throw error;
  }
  // 目录里除了人物还有 `links.json` 这类文件。先按 id 格式过滤，
  // 否则每读一次列表都要为它们各抛一次 404 再吞掉。
  const ids = names.filter((name) => /^[A-Za-z0-9]+$/.test(name));
  // 并发读，不要 for + await 串行：读每人是两次独立的小文件 IO，
  // 串行时 120 人就是 240 次排队往返，并发后由文件系统自己调度。
  const people = await Promise.all(
    ids.map(async (name) => {
      try {
        return await readPerson(name, userDataDir);
      } catch (error) {
        // 单个人坏掉（目录残留、meta 损坏）不该让整张列表 500。
        if (!(error instanceof PeopleError)) throw error;
        return undefined;
      }
    }),
  );
  return people.filter((person): person is Person => person !== undefined);
}

export async function findPersonByLabel(label: string, userDataDir?: string): Promise<Person | undefined> {
  const wanted = label.trim();
  if (!wanted) return undefined;
  return (await listPeople(userDataDir)).find((person) => personLabels(person).includes(wanted));
}

export async function createPerson(name: string, userDataDir?: string): Promise<{ person: Person; created: boolean }> {
  const trimmed = name.trim();
  if (!trimmed) throw new PeopleError("称呼不能为空", 400);
  const existing = await findPersonByLabel(trimmed, userDataDir);
  if (existing) return { person: existing, created: false };

  const now = new Date().toISOString();
  const person: Person = {
    id: newId(),
    name: trimmed,
    nicknames: [],
    shortNames: [],
    createdAt: now,
    updatedAt: now,
  };
  const dir = personDir(person.id, userDataDir);
  await mkdir(dir, { recursive: true });
  await writeAtomic(path.join(dir, "meta.json"), personFile(person));
  await writeAtomic(path.join(dir, "profile.md"), profileWithName(EMPTY_PROFILE, trimmed));
  await writeAtomic(path.join(dir, "digest.md"), EMPTY_DIGEST);
  await writeAtomic(path.join(dir, "current.md"), EMPTY_CURRENT);
  await writeAtomic(path.join(dir, "entries.jsonl"), "");
  await refreshLabel(person.id, userDataDir);
  return { person, created: true };
}

export async function getPersonRecord(id: string, userDataDir?: string): Promise<{ person: Person; profile: string; digest: string; current: string }> {
  const person = await readPerson(id, userDataDir);
  const dir = personDir(id, userDataDir);
  const [rawProfile, digest, current] = await Promise.all([
    readFile(path.join(dir, "profile.md"), "utf-8"),
    readFile(path.join(dir, "digest.md"), "utf-8"),
    // 阶段 4 之前建的目录没有 current.md，缺失按空判断处理，不让人打不开。
    readFile(path.join(dir, "current.md"), "utf-8").catch(() => ""),
  ]);
  // 旧档案的栏目名是「个人资料」：下发前统一成「资料」，两个端读到的标题才一致。
  const profile = normalizeLegacyHeadings(rawProfile);
  return { person, profile, digest, current };
}

/** 只改标题行，不动正文。旧数据不必重写盘，读到就是新名字。 */
export function normalizeLegacyHeadings(markdown: string): string {
  return Object.entries(LEGACY_PROFILE_HEADINGS).reduce(
    (text, [from, to]) => text.split(from).join(to),
    markdown,
  );
}

export type PersonMetaPatch = {
  name?: string;
  nicknames?: string[];
  shortNames?: string[];
  relation?: string;
  location?: string;
  role?: string;
  birthday?: string;
  contact?: string;
  howMet?: string;
  facts?: PersonFact[];
};

/**
 * 改一个人的基本信息。
 *
 * 只做一件事：把档案「## 基本信息」那一段按 patch 重渲染。以前这里是
 * 「写 meta + 再同步回档案」两步，两步之间任何遗漏都会留下两份不一致的数据；
 * 现在档案就是唯一真相，改档案即改事实。
 */
export async function updatePersonMeta(id: string, patch: PersonMetaPatch, userDataDir?: string): Promise<Person> {
  const { normalizeFacts, updateBasicSection } = await import("./profile-meta.js");
  const person = await readPerson(id, userDataDir);
  const next: Person = {
    ...person,
    name: patch.name !== undefined ? patch.name.trim() : person.name,
    nicknames: patch.nicknames !== undefined ? cleanList(patch.nicknames) : person.nicknames,
    shortNames: patch.shortNames !== undefined ? cleanList(patch.shortNames) : person.shortNames,
    relation: patch.relation !== undefined ? cleanOptional(patch.relation) : person.relation,
    location: patch.location !== undefined ? cleanOptional(patch.location) : person.location,
    role: patch.role !== undefined ? cleanOptional(patch.role) : person.role,
    birthday: patch.birthday !== undefined ? cleanOptional(patch.birthday) : person.birthday,
    contact: patch.contact !== undefined ? cleanOptional(patch.contact) : person.contact,
    howMet: patch.howMet !== undefined ? cleanOptional(patch.howMet) : person.howMet,
    facts: patch.facts !== undefined ? normalizeFacts(patch.facts) : person.facts,
  };
  if (!next.name) throw new PeopleError("称呼不能为空", 400);
  await assertNamesFree(personLabels(next), id, userDataDir);
  // 写档案：称呼改名要连带正文里旧名字的出现，其余槽位整段重渲染。
  await updateBasicSection(id, person, next, userDataDir);
  await touchPerson(id, userDataDir);
  return next;
}

/** @deprecated 用 [updatePersonMeta]，保留别名以免路由漏改。 */
export async function updatePersonNames(
  id: string,
  patch: { name?: string; nicknames?: string[]; shortNames?: string[] },
  userDataDir?: string,
): Promise<Person> {
  return updatePersonMeta(id, patch, userDataDir);
}

export async function deletePerson(id: string, userDataDir?: string): Promise<void> {
  await readPerson(id, userDataDir);
  await rm(personDir(id, userDataDir), { recursive: true, force: true });
  forgetLabel(id, userDataDir);
  // 边表是跨人的：删掉这个人之后，别人页面上指向他的那一行也要消失，
  // 否则会留下一个没有名字的空白关系。
  const { removeLinksWithPerson } = await import("./links.js");
  await removeLinksWithPerson(id, userDataDir);
}

export async function readEntries(id: string, userDataDir?: string): Promise<PersonEntry[]> {
  await readPerson(id, userDataDir);
  let raw = "";
  try {
    raw = await readFile(path.join(personDir(id, userDataDir), "entries.jsonl"), "utf-8");
  } catch (error) {
    if ((error as NodeJS.ErrnoException).code === "ENOENT") return [];
    throw error;
  }
  const entries: PersonEntry[] = [];
  for (const line of raw.split("\n")) {
    if (!line.trim()) continue;
    entries.push(JSON.parse(line) as PersonEntry);
  }
  return entries;
}

/**
 * 只取最后一条原文，供列表预览。
 *
 * 列表只要一句话，`readEntries` 却会把整份 JSONL 读完再逐行 parse：
 * 每人几百条时，N 个人就是几万次 JSON.parse，全部为了取最后一行。
 * 这里从文件尾部倒着找最后一个完整行，开销只和最后一行的长度有关。
 *
 * 不做 `readPerson` 存在性校验：调用方（列表路由）已经拿到了 person，
 * 再读一次档案纯属重复。
 */
export async function readLastEntryPreview(id: string, userDataDir?: string): Promise<string> {
  const file = path.join(personDir(id, userDataDir), "entries.jsonl");
  let handle;
  try {
    handle = await open(file, "r");
    const { size } = await handle.stat();
    if (size === 0) return "空";
    // 从尾部读 4KB 足够找到最后一行；单条原文超过 4KB 时按这 4KB 的内容截断也能给出预览。
    const length = Math.min(4096, size);
    const buffer = Buffer.alloc(length);
    await handle.read(buffer, 0, length, size - length);
    const text = buffer.toString("utf-8").replace(/\n+$/, "");
    const line = text.slice(text.lastIndexOf("\n") + 1);
    if (!line.trim()) return "空";
    const entry = JSON.parse(line) as PersonEntry;
    return lastEntryPreview([entry]);
  } catch (error) {
    if ((error as NodeJS.ErrnoException).code === "ENOENT") return "空";
    // 尾块切在多字节字符中间时 JSON.parse 会抛：此时退回完整读，保证列表不出空预览。
    return lastEntryPreview(await readEntries(id, userDataDir));
  } finally {
    await handle?.close().catch(() => undefined);
  }
}

export function pageEntries(entries: PersonEntry[], before: string | undefined, limit: number): { entries: PersonEntry[]; hasMore: boolean } {
  let pool = entries;
  if (before) {
    const index = entries.findIndex((entry) => entry.id === before);
    pool = index === -1 ? entries.filter((entry) => entry.at < before) : entries.slice(0, index);
  }
  const hasMore = pool.length > limit;
  return { entries: pool.slice(Math.max(0, pool.length - limit)), hasMore };
}

export function entriesAfter(entries: PersonEntry[], organizedAt?: string): PersonEntry[] {
  if (!organizedAt) return entries;
  const cursor = Date.parse(organizedAt);
  return entries.filter((entry) => Date.parse(entry.at) > cursor);
}

export async function appendEntry(
  id: string,
  input: { kind: "line" | "note"; speaker?: "me" | "them"; text: string },
  userDataDir?: string,
): Promise<{ person: Person; entry: PersonEntry }> {
  const text = input.text ?? "";
  if (!text.trim()) throw new PeopleError("文字不能为空", 400);
  if (input.kind !== "line" && input.kind !== "note") throw new PeopleError("kind 只能是 line 或 note", 400);
  if (input.kind === "line" && input.speaker !== "me" && input.speaker !== "them") {
    throw new PeopleError("speaker 只能是 me 或 them", 400);
  }
  if (input.kind === "note" && input.speaker) throw new PeopleError("自述不要带 speaker", 400);

  const person = await readPerson(id, userDataDir);
  const entries = await readEntries(id, userDataDir);
  const entry: PersonEntry = {
    id: newId(),
    at: nextAt(entries.at(-1)?.at),
    kind: input.kind,
    text,
    ...(input.kind === "line" ? { speaker: input.speaker } : {}),
  };
  await writeAtomic(path.join(personDir(id, userDataDir), "entries.jsonl"), `${entries.map((item) => JSON.stringify(item)).concat(JSON.stringify(entry)).join("\n")}\n`);
  const updated = { ...person, updatedAt: entry.at };
  await savePerson(updated, userDataDir);
  return { person: updated, entry };
}

export async function patchEntry(
  id: string,
  entryId: string,
  patch: { text?: string; speaker?: "me" | "them" },
  userDataDir?: string,
): Promise<PersonEntry> {
  const entries = await readEntries(id, userDataDir);
  const entry = entries.find((item) => item.id === entryId);
  if (!entry) throw new PeopleError("文件不存在或已被删除", 404);
  if (patch.text !== undefined) {
    if (!patch.text.trim()) throw new PeopleError("文字不能为空", 400);
    entry.text = patch.text;
  }
  if (patch.speaker !== undefined) {
    if (entry.kind !== "line") throw new PeopleError("自述不能改说话人", 400);
    if (patch.speaker !== "me" && patch.speaker !== "them") throw new PeopleError("speaker 只能是 me 或 them", 400);
    entry.speaker = patch.speaker;
  }
  await writeAtomic(path.join(personDir(id, userDataDir), "entries.jsonl"), `${entries.map((item) => JSON.stringify(item)).join("\n")}\n`);
  const person = await readPerson(id, userDataDir);
  await savePerson({ ...person, updatedAt: new Date().toISOString() }, userDataDir);
  return entry;
}

export async function deleteEntry(id: string, entryId: string, userDataDir?: string): Promise<void> {
  const entries = await readEntries(id, userDataDir);
  if (!entries.some((item) => item.id === entryId)) throw new PeopleError("文件不存在或已被删除", 404);
  const next = entries.filter((item) => item.id !== entryId);
  const body = next.length ? `${next.map((item) => JSON.stringify(item)).join("\n")}\n` : "";
  await writeAtomic(path.join(personDir(id, userDataDir), "entries.jsonl"), body);
  const person = await readPerson(id, userDataDir);
  await savePerson({ ...person, updatedAt: new Date().toISOString() }, userDataDir);
}

export async function saveProfileDocument(
  id: string,
  markdown: string,
  userDataDir?: string,
  options: { summary?: string } = {},
): Promise<Person> {
  if (!profileHeadingsComplete(markdown)) throw new PeopleError("档案标题不完整", 400);
  const names = namesFromProfile(markdown);
  if (!names.name) throw new PeopleError("称呼不能为空", 400);
  const person = await readPerson(id, userDataDir);
  await assertNamesFree(personLabels({ ...person, ...names }), id, userDataDir);
  const file = path.join(personDir(id, userDataDir), "profile.md");
  // 砍半保护：用户要求压缩（summary 含「精简」）时放行（plan §3.3）。
  if (!summaryAllowsCondense(options.summary)) {
    const previous = await readFile(file, "utf-8").catch(() => "");
    if (shrinksByHalf(previous, markdown)) {
      throw new PeopleError("新档案行数不足原来的一半；确需压缩请在提案 summary 中写明「精简」", 400);
    }
  }
  await writeAtomic(file, markdown.endsWith("\n") ? markdown : `${markdown}\n`);
  // 这里不再回写 meta：档案就是唯一真相，写进去的内容本身就是全部事实。
  // 以前要把「基本信息」解析回 meta 再同步一遍，是为了追平两份数据；
  // 现在读的时候直接从这份档案解析，没有第二个副本要维护。
  const { identityFromProfileMarkdown, factsFromBasicSection } = await import("./profile-meta.js");
  await touchPerson(id, userDataDir);
  await refreshLabel(id, userDataDir);
  return {
    ...person,
    ...names,
    ...identityFromProfileMarkdown(markdown),
    facts: factsFromBasicSection(markdown),
  };
}

export function personIdFromProfilePath(inputPath: string): string | undefined {
  const match = /^people\/([A-Za-z0-9]+)\/profile\.md$/.exec(inputPath.replaceAll("\\", "/"));
  return match?.[1];
}

export function personIdFromCurrentPath(inputPath: string): string | undefined {
  const match = /^people\/([A-Za-z0-9]+)\/current\.md$/.exec(inputPath.replaceAll("\\", "/"));
  return match?.[1];
}

/**
 * 整篇替换 `current.md`（plan_people_reply §4：「同一次整理替换 current.md」）。
 *
 * 与 `digest.md` 相反，这里**不追加**：当前判断只保留最新一份，
 * 否则每轮都多一段，很快又要截断。超过 1500 字时返回 `written: false`，
 * 文件保持原样——这次不替换，而不是写进一份长文。
 *
 * 不碰 `organizedAt`：游标由 `appendDigest` 推进，两个文件各管各的。
 */
export async function replaceCurrent(
  id: string,
  markdown: string,
  userDataDir?: string,
): Promise<{ written: boolean; length: number }> {
  const body = currentBody(markdown);
  if (!body) return { written: false, length: 0 };
  if (body.length > CURRENT_CHAR_LIMIT) return { written: false, length: body.length };
  const file = path.join(personDir(id, userDataDir), "current.md");
  await writeAtomic(file, `---\nschemaVersion: 1\n---\n\n${body}\n`);
  return { written: true, length: body.length };
}

export async function appendDigest(id: string, paragraph: string, organizedAt: string, userDataDir?: string): Promise<void> {
  // 空内容 → no-op，不写盘（plan §3.3）。
  // 模型有时会把提示词里的版本头原样抄回来，写进文件下次又被当成正文喂回去，
  // 一路滚成「分割线 + schemaVersion: 1」。落盘前连同正文中段的那份一起剥掉。
  const body = stripVersionHeaderNoise(paragraph);
  if (!body) return;
  await withPersonLock(id, async () => {
    const person = await readPerson(id, userDataDir);
    const file = path.join(personDir(id, userDataDir), "digest.md");
    const current = await readFile(file, "utf-8");
    await writeAtomic(file, `${current.trimEnd()}\n\n${body}\n`);
    await savePerson({ ...person, organizedAt: laterStamp(person.organizedAt, organizedAt) }, userDataDir);
  });
}

/** 记一次整理的结局。只在 `meta.json` 上写这一小块，不与简报正文混在一起。 */
export async function recordOrganizeOutcome(
  id: string,
  outcome: OrganizeOutcome,
  userDataDir?: string,
): Promise<void> {
  await withPersonLock(id, async () => {
    const person = await readPerson(id, userDataDir);
    await savePerson({ ...person, lastOrganize: outcome }, userDataDir);
  });
}

/**
 * 记下「自动整理今天已经跑过」。
 *
 * 成功、跳过、失败都写：失败也算跑过，否则模型挂了的时候每条消息都会重试一次，
 * 一天烧几十次同样的错误。真挂了要看 `lastOrganize.message`，不是靠重试。
 */
export async function markOrganizeDay(
  id: string,
  day: string,
  userDataDir?: string,
): Promise<void> {
  await withPersonLock(id, async () => {
    const person = await readPerson(id, userDataDir);
    await savePerson({ ...person, organizeWindow: { day } }, userDataDir);
  });
}

export async function writeProfileIfComplete(
  id: string,
  markdown: string,
  userDataDir?: string,
  options: { summary?: string } = {},
): Promise<boolean> {
  if (!profileHeadingsComplete(markdown)) return false;
  await saveProfileDocument(id, markdown, userDataDir, options);
  return true;
}

export function lastEntryPreview(entries: PersonEntry[]): string {
  const text = entries.at(-1)?.text.replace(/\s+/g, " ").trim() ?? "";
  if (!text) return "空";
  return text.length > 80 ? text.slice(0, 80) : text;
}

function cleanList(values: string[]): string[] {
  const seen = new Set<string>();
  const names: string[] = [];
  for (const value of values) {
    const name = value.trim();
    if (!name || seen.has(name)) continue;
    seen.add(name);
    names.push(name);
  }
  return names;
}

function nextAt(previous?: string): string {
  let ms = Date.now();
  if (previous) {
    const prev = Date.parse(previous);
    if (Number.isFinite(prev) && ms <= prev) ms = prev + 1;
  }
  return new Date(ms).toISOString();
}
