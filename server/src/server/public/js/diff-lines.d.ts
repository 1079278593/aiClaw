/**
 * `diff-lines.js` 的类型声明。
 *
 * public 下的 `.js` 是浏览器直接加载的静态资源，不参与 tsc 编译（没有 allowJs），
 * 但服务端测试要能 import 它来验证算法，所以补一份声明。实现改了字段，
 * 这里要一起改——两份文件挨着放就是为了让人看见。
 */
export type DiffKind = "same" | "added" | "removed";

export interface DiffLine {
  kind: DiffKind;
  text: string;
  oldLine: number | null;
  newLine: number | null;
}

export interface DiffSummary {
  added: number;
  removed: number;
  empty: boolean;
}

export declare const DIFF_SAME: "same";
export declare const DIFF_ADDED: "added";
export declare const DIFF_REMOVED: "removed";
export declare const MAX_DIFF_CELLS: number;

export declare function diffLines(base: string | null | undefined, proposed: string | null | undefined): DiffLine[];
export declare function summarizeDiff(lines: DiffLine[]): DiffSummary;
