/**
 * 称呼索引：一句话里出现了库里哪个人的名字（称呼 / 昵称 / 简称）。
 *
 * ## 为什么不是每轮扫一遍
 *
 * 一千个人就是每轮两次小文件读乘人数，数据目录还在 NAS 上。这里只用内存：
 * 进程内 `Map<personId, labels>`，第一次用到时构建一次（`readdir` 一次 +
 * 每人一次 `readPerson`），之后为零。冷启动付一次账，不是每轮付。
 *
 * ## 为什么不落盘成 `_labels.json`
 *
 * 那要多一份派生文件、多一条写路径、多一个会不一致的地方：`version`、
 * `mtimeMs` 校准、启动重建、原子写。内存索引失效只需要在写入口调
 * `refreshLabel(id)`；漏挂的入口由契约测试（`labels.test.ts`）兜住。
 *
 * ## 唯一的正确性前提
 *
 * 索引只是提示，从不参与写盘。过期了最多是这一轮没认出来，不会写错档案。
 * 所以构建失败时直接本轮跳过，不退回「每轮全量扫」——那正是要消除的东西。
 */

import { readdir } from "node:fs/promises";
import { watch, type FSWatcher } from "node:fs";
import { getPaths } from "../config/paths.js";
import { logger } from "../logger/index.js";

const ID_RE = /^[A-Za-z0-9]+$/;

/** 单字标签几乎一定会误伤（「我」「王」），不参与匹配。 */
export const MIN_LABEL_LENGTH = 2;

type LabelMap = Map<string, string[]>;

/** 每个数据目录一份：测试与多租户都会各自换目录。 */
const indexes = new Map<string, LabelMap>();
/** 正在构建中的目录，避免并发对话各扫一遍。 */
const building = new Map<string, Promise<LabelMap | undefined>>();
/** 已判定为「暂时不可用」的目录：下次调用直接跳过，直到显式失效。 */
const broken = new Set<string>();
/** 每个目录一个 `fs.watch` 句柄，避免重复注册。 */
const watchers = new Map<string, FSWatcher>();

function indexKey(userDataDir?: string): string {
  return getPaths(userDataDir).base;
}

async function buildIndex(userDataDir?: string): Promise<LabelMap | undefined> {
  // 动态 import：`store.ts` 需要静态 import 本模块的 `refreshLabel`，
  // 静态互相 import 成环。这里只在函数体内取用，环就不存在。
  const { readPerson, personLabels } = await import("./store.js");
  let names: string[];
  try {
    names = await readdir(getPaths(userDataDir).people);
  } catch (error) {
    // 目录还没建：空库，不是错误。
    if ((error as NodeJS.ErrnoException).code === "ENOENT") return new Map();
    throw error;
  }
  const ids = names.filter((name) => ID_RE.test(name));
  const entries = await Promise.all(
    ids.map(async (id): Promise<[string, string[]] | undefined> => {
      try {
        const person = await readPerson(id, userDataDir);
        return [person.id, personLabels(person)];
      } catch {
        // 单个目录坏掉不该让整张索引不可用。
        return undefined;
      }
    }),
  );
  const map: LabelMap = new Map();
  for (const entry of entries) if (entry) map.set(entry[0], entry[1]);
  return map;
}

/**
 * 取索引。构建失败返回 `undefined`（调用方本轮跳过），并短期记住失败，
 * 避免每条消息都去撞同一个坏目录。
 */
export async function getLabelIndex(userDataDir?: string): Promise<LabelMap | undefined> {
  const key = indexKey(userDataDir);
  if (broken.has(key)) return undefined;
  const cached = indexes.get(key);
  if (cached) return cached;
  const inflight = building.get(key);
  if (inflight) return inflight;
  const task = (async () => {
    try {
      const map = await buildIndex(userDataDir);
      if (map) indexes.set(key, map);
      // 索引建成之后再挂 watcher：目录不存在时不必注册（会 ENOENT）。
      watchPeopleLabels(userDataDir);
      return map;
    } catch {
      broken.add(key);
      return undefined;
    } finally {
      building.delete(key);
    }
  })();
  building.set(key, task);
  return task;
}

/** 一个人改完档案后调。只重读这一个人，不动别人。 */
export async function refreshLabel(personId: string, userDataDir?: string): Promise<void> {
  const key = indexKey(userDataDir);
  const map = indexes.get(key);
  // 索引还没建过：无需预热，第一次用到时会整体构建。
  if (!map) return;
  try {
    const { readPerson, personLabels } = await import("./store.js");
    map.set(personId, personLabels(await readPerson(personId, userDataDir)));
    broken.delete(key);
  } catch {
    // 读不到（刚好被删）就当它没有标签。
    map.delete(personId);
  }
}

/** 删人后调。 */
export function forgetLabel(personId: string, userDataDir?: string): void {
  indexes.get(indexKey(userDataDir))?.delete(personId);
}

/** 外部改动兜底：整份作废，下次用到时重建。 */
export function invalidateLabelIndex(userDataDir?: string): void {
  const key = indexKey(userDataDir);
  indexes.delete(key);
  broken.delete(key);
}

/** 测试用：清掉所有进程内状态。 */
export function resetLabelIndexes(): void {
  for (const handle of watchers.values()) {
    try {
      handle.close();
    } catch {
      // 已经关了，忽略。
    }
  }
  watchers.clear();
  indexes.clear();
  building.clear();
  broken.clear();
}

/**
 * `people/` 的外部改动兜底（与 `index/watcher.ts` 同一套约定）。
 *
 * 事件只当提示：不看事件内容，按 id 重读那一个人；重复、丢失、指向不存在的
 * 路径都不影响正确性——索引只用于这一轮提示，从不参与写盘。watcher 不可用
 * （递归不支持、inotify 配额满）只记 debug，最坏是匹配滞后到下次进程启动。
 *
 * 这是「模型或人用别的手段改了档案」的那条路兜底。四个正常写入口已经各自
 * 调了 `refreshLabel`，漏挂也由契约测试兜住，watcher 只是最后一层。
 */
export function watchPeopleLabels(userDataDir?: string): void {
  const key = indexKey(userDataDir);
  if (watchers.has(key)) return;
  const dir = getPaths(userDataDir).people;
  let handle: FSWatcher;
  try {
    handle = watch(dir, { recursive: true }, (_event, filename) => {
      const rel = `${filename ?? ""}`.replaceAll("\\", "/");
      // 只关心 `profile.md`；`meta.json`、原文、`links.json` 都不影响称呼。
      if (!rel.endsWith("profile.md")) return;
      const id = rel.split("/")[0] ?? "";
      if (!ID_RE.test(id)) return;
      void refreshLabel(id, userDataDir);
    });
  } catch (error) {
    logger.debug(`label watcher unavailable: ${(error as Error).message}`);
    return;
  }
  handle.on("error", (error) => {
    logger.debug(`label watcher disabled: ${(error as Error).message}`);
    watchers.delete(key);
    try {
      handle.close();
    } catch {
      // 已经坏了，忽略。
    }
  });
  // 不阻塞进程退出：它只是缓存失效的加速。
  handle.unref?.();
  watchers.set(key, handle);
}

export type LabelMatch = {
  personId: string;
  /** 这一轮里命中的标签，按长度降序。 */
  labels: string[];
};

/**
 * 在一段文本里找人物。命中「标签整体作为子串」，中文没有词边界，按词切反而漏。
 *
 * 同一句话可能命中多个人（一个称呼正好是另一个人昵称的子串），全部返回，
 * 由调用方决定是否消歧——这里不做猜测。
 */
export async function matchPersonLabels(
  text: string,
  options: { excludePersonId?: string; userDataDir?: string } = {},
): Promise<LabelMatch[]> {
  const body = text ?? "";
  if (!body.trim()) return [];
  const index = await getLabelIndex(options.userDataDir);
  if (!index) return [];
  const hits = new Map<string, string[]>();
  for (const [personId, labels] of index) {
    if (personId === options.excludePersonId) continue;
    for (const label of labels) {
      if ([...label].length < MIN_LABEL_LENGTH) continue;
      if (!body.includes(label)) continue;
      const list = hits.get(personId) ?? [];
      if (!list.includes(label)) list.push(label);
      hits.set(personId, list);
    }
  }
  return [...hits.entries()]
    .map(([personId, labels]) => ({
      personId,
      labels: labels.sort((a, b) => [...b].length - [...a].length),
    }))
    .sort((a, b) => b.labels[0].length - a.labels[0].length);
}
