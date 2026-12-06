/**
 * 逐行文本差异。与 App 端 `mobile/lib/src/text_diff.dart` 是同一套算法
 * （LCS 回溯），改动一边时另一边要一起改——两端的「查看改动」看起来必须是
 * 同一个东西，不能 Web 逐行、App 又是两篇文章。
 *
 * 只做行级，不做词级/字符级：中文没有空格分词，字符级高亮在整行几乎全变时
 * 会糊成一片色块，反而更难读。
 */

export const DIFF_SAME = "same";
export const DIFF_ADDED = "added";
export const DIFF_REMOVED = "removed";

/** @typedef {"same"|"added"|"removed"} DiffKind */
/**
 * @typedef {object} DiffLine
 * @property {DiffKind} kind
 * @property {string} text
 * @property {number|null} oldLine
 * @property {number|null} newLine
 */

/** LCS 表的格子上限，超过就退化成「整体替换」，避免大文件卡住主线程。 */
export const MAX_DIFF_CELLS = 400 * 1000;

function splitLines(text) {
  const normalized = String(text ?? "").replace(/\r\n/g, "\n").replace(/\r/g, "\n");
  if (!normalized) return [];
  const lines = normalized.split("\n");
  // 单个结尾换行由服务端补齐，不该算成多出来的一行。
  if (lines.length > 1 && lines[lines.length - 1] === "") lines.pop();
  return lines;
}

function lcsOps(a, b) {
  if (a.length === 0 && b.length === 0) return [];
  if (a.length === 0) return b.map((text) => ({ kind: DIFF_ADDED, text }));
  if (b.length === 0) return a.map((text) => ({ kind: DIFF_REMOVED, text }));
  if (a.length * b.length > MAX_DIFF_CELLS) {
    return [
      ...a.map((text) => ({ kind: DIFF_REMOVED, text })),
      ...b.map((text) => ({ kind: DIFF_ADDED, text })),
    ];
  }

  const n = a.length;
  const m = b.length;
  const table = Array.from({ length: n + 1 }, () => new Int32Array(m + 1));
  for (let i = n - 1; i >= 0; i -= 1) {
    for (let j = m - 1; j >= 0; j -= 1) {
      table[i][j] = a[i] === b[j]
        ? table[i + 1][j + 1] + 1
        : Math.max(table[i + 1][j], table[i][j + 1]);
    }
  }

  const ops = [];
  let i = 0;
  let j = 0;
  while (i < n && j < m) {
    if (a[i] === b[j]) {
      ops.push({ kind: DIFF_SAME, text: a[i] });
      i += 1;
      j += 1;
    } else if (table[i + 1][j] >= table[i][j + 1]) {
      ops.push({ kind: DIFF_REMOVED, text: a[i] });
      i += 1;
    } else {
      ops.push({ kind: DIFF_ADDED, text: b[j] });
      j += 1;
    }
  }
  while (i < n) {
    ops.push({ kind: DIFF_REMOVED, text: a[i] });
    i += 1;
  }
  while (j < m) {
    ops.push({ kind: DIFF_ADDED, text: b[j] });
    j += 1;
  }
  return ops;
}

/**
 * @returns {DiffLine[]}
 */
export function diffLines(base, proposed) {
  const ops = lcsOps(splitLines(base), splitLines(proposed));
  const out = [];
  let oldNo = 1;
  let newNo = 1;
  for (const op of ops) {
    if (op.kind === DIFF_SAME) {
      out.push({ ...op, oldLine: oldNo, newLine: newNo });
      oldNo += 1;
      newNo += 1;
    } else if (op.kind === DIFF_REMOVED) {
      out.push({ ...op, oldLine: oldNo, newLine: null });
      oldNo += 1;
    } else {
      out.push({ ...op, oldLine: null, newLine: newNo });
      newNo += 1;
    }
  }
  return out;
}

export function summarizeDiff(lines) {
  let added = 0;
  let removed = 0;
  for (const line of lines) {
    if (line.kind === DIFF_ADDED) added += 1;
    if (line.kind === DIFF_REMOVED) removed += 1;
  }
  return { added, removed, empty: added === 0 && removed === 0 };
}
