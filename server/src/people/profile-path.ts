/**
 * 从 `profile.md` 的绝对路径反推人物 id，并在写盘后同步称呼索引。
 *
 * 单独一个文件是为了让 `tools/file-tools.ts` 与测试共用同一段判定：
 * 正则写两遍，迟早一处改了一处没改，索引就悄悄开始漏人。
 */

import { refreshLabel } from "./labels.js";

/** `.../people/<id>/profile.md` → `<id>`；不是这个形状返回 `undefined`。 */
export function personIdFromProfilePath(absFile: string): string | undefined {
  const match = /(?:^|[\\/])people[\\/]([A-Za-z0-9]+)[\\/]profile\.md$/.exec(absFile);
  return match?.[1];
}

/**
 * 模型用 `write` / `edit` 直接改档案时调用。
 *
 * 这是 `profile-meta.ts` 注释里点名的那条路径：不走 `updateBasicSection`，
 * 所以索引必须在这里单独挂一次。读写失败不冒泡——档案已经写进去了，
 * 索引只是提速，下次重建会追平。
 */
export async function refreshProfileLabelForPath(absFile: string): Promise<void> {
  const id = personIdFromProfilePath(absFile);
  if (!id) return;
  await refreshLabel(id).catch(() => undefined);
}
