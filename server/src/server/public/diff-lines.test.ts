import { describe, expect, it } from "vitest";
import { diffLines, summarizeDiff, MAX_DIFF_CELLS, type DiffLine } from "./js/diff-lines.js";

/**
 * 与 App 端 `mobile/lib/src/text_diff.dart` 共用同一套算法，
 * 两边的用例也应当成对存在——改了一端而另一端没改，是这类功能最容易出的错。
 */
describe("行级 diff", () => {
  it("完全相同时全是 same", () => {
    const lines = diffLines("甲\n乙\n丙\n", "甲\n乙\n丙\n");
    expect(lines.every((l: DiffLine) => l.kind === "same")).toBe(true);
    expect(summarizeDiff(lines).empty).toBe(true);
  });

  it("改一行只报这一行增删", () => {
    const lines = diffLines("甲\n乙\n丙\n", "甲\n乙改\n丙\n");
    const summary = summarizeDiff(lines);
    expect(summary.added).toBe(1);
    expect(summary.removed).toBe(1);
    expect(lines.filter((l: DiffLine) => l.kind === "same")).toHaveLength(2);
  });

  it("新增行的旧行号为空，新行号有值", () => {
    const lines = diffLines("甲\n丙\n", "甲\n乙\n丙\n");
    const added = lines.find((l: DiffLine) => l.kind === "added")!;
    expect(added.text).toBe("乙");
    expect(added.oldLine).toBeNull();
    expect(added.newLine).toBe(2);
  });

  it("删除行的新行号为空", () => {
    const lines = diffLines("甲\n乙\n丙\n", "甲\n丙\n");
    const removed = lines.find((l: DiffLine) => l.kind === "removed")!;
    expect(removed.text).toBe("乙");
    expect(removed.newLine).toBeNull();
    expect(removed.oldLine).toBe(2);
  });

  it("末尾换行不算一次改动", () => {
    expect(summarizeDiff(diffLines("甲\n乙\n", "甲\n乙")).empty).toBe(true);
  });

  it("CRLF 与 LF 不产生整篇改动", () => {
    expect(summarizeDiff(diffLines("甲\r\n乙\r\n", "甲\n乙\n")).empty).toBe(true);
  });

  it("新建文件时全是新增", () => {
    const lines = diffLines("", "第一行\n第二行\n");
    expect(summarizeDiff(lines).added).toBe(2);
    expect(lines.every((l: DiffLine) => l.kind === "added")).toBe(true);
  });

  it("行号在改动前后仍然对得上", () => {
    const lines = diffLines("甲\n乙\n丙\n", "甲\n丙\n");
    const last = lines[lines.length - 1];
    expect(last.text).toBe("丙");
    expect(last.oldLine).toBe(3);
    expect(last.newLine).toBe(2);
  });

  it("超过格子上限时退化成整体替换，仍能区分增删", () => {
    const rows = Math.ceil(Math.sqrt(MAX_DIFF_CELLS)) + 50;
    const base = Array.from({ length: rows }, (_, i) => `旧 ${i}`).join("\n");
    const next = Array.from({ length: rows }, (_, i) => `新 ${i}`).join("\n");
    const summary = summarizeDiff(diffLines(base, next));
    expect(summary.removed).toBe(rows);
    expect(summary.added).toBe(rows);
  });
});
