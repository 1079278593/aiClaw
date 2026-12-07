import { readFile, readdir, writeFile } from "node:fs/promises";
import { extname, resolve, sep } from "node:path";
import type { Config } from "../../config/index.js";
import { getPaths } from "../../config/paths.js";
import { isSystemMetaFile } from "../../index/indexer.js";
import { createTriliumClient } from "../../trilium/client.js";
import {
  isTriliumBrowserPath,
  isTriliumEnabled,
  triliumChildBrowserPath,
  triliumNoteIdFromBrowserPath,
} from "../../trilium/paths.js";
import { triliumContentToPreview, triliumNoteKind } from "../../trilium/preview.js";
import { IMAGE_MIME_BY_EXT, isImageFile, isTextFile } from "./media.js";

export type DocBrowserEntry = {
  name: string;
  path: string;
  kind: "file" | "directory";
  /**
   * 目录里有多少篇可打开的正文（递归统计，跳过 `_index.md` 这类系统元数据）。
   *
   * 移动端「目录」列表要在行尾显示数量，和心得文件夹一致——否则用户在手机上
   * 完全看不出这个目录是空壳还是装着十几篇笔记，只能一层层点进去试。
   * 文件不带这个字段。
   */
  count?: number;
};

/** 统计目录下的正文篇数。加了两道闸，避免一个巨型知识库把列表拖慢。 */
const MAX_COUNT_DEPTH = 6;
const MAX_COUNT_FILES = 2000;

async function countDocsInDirectory(absolutePath: string, depth = 0): Promise<number> {
  if (depth > MAX_COUNT_DEPTH) return 0;
  let entries;
  try {
    entries = await readdir(absolutePath, { withFileTypes: true });
  } catch {
    return 0;
  }
  let total = 0;
  for (const entry of entries) {
    if (isSystemMetaFile(entry.name)) continue;
    if (entry.isFile()) {
      total += 1;
    } else if (entry.isDirectory()) {
      total += await countDocsInDirectory(`${absolutePath}/${entry.name}`, depth + 1);
    }
    // 大库只数到上限为止：数量本来就是个规模提示，不需要精确到千位。
    if (total >= MAX_COUNT_FILES) return MAX_COUNT_FILES;
  }
  return total;
}

/**
 * 文档浏览器服务的根：`knowledge_base` 是主文档库，`distill` 是只读派生物。
 *
 * 蒸馏区纳入浏览器的理由（plan_distill §4「前端」）：它虽然主要由 Agent 读，
 * 但**人必须能核对 AI 到底总结了什么**，否则「AI 记住了错误结论」就无从发现。
 * 只给读：写入仍走 `resolveDocBrowserPath` 之外的工具口径（`distill` 由 AI 写）。
 */
const DOC_BROWSER_ROOTS = new Set(["knowledge_base", "distill"]);

/** 只读根：可以列、可以打开，但 `PUT /api/documents/content` 一律拒绝。 */
const READ_ONLY_DOC_ROOTS = new Set(["distill"]);

function normalizeDocBrowserPath(inputPath: string): string {
  return inputPath.replaceAll("\\", "/").replace(/^\/+|\/+$/g, "");
}

export function resolveDocBrowserPath(inputPath: string): { relativePath: string; absolutePath: string } {
  const relativePath = normalizeDocBrowserPath(inputPath);
  const parts = relativePath.split("/").filter(Boolean);
  if (parts.length === 0) throw new Error("Missing document path");
  if (!DOC_BROWSER_ROOTS.has(parts[0])) throw new Error("Document path not allowed");

  const absolutePath = resolve(getPaths().base, relativePath);
  const expectedRoot = resolve(getPaths().base, parts[0]);
  if (absolutePath !== expectedRoot && !absolutePath.startsWith(expectedRoot + sep)) {
    throw new Error("Document path not allowed");
  }
  return { relativePath, absolutePath };
}

async function listTriliumEntries(inputPath: string, config: Config): Promise<{ path: string; entries: DocBrowserEntry[] }> {
  if (!isTriliumEnabled(config.tools.trilium.enabled, config.tools.trilium.token)) {
    throw new Error("Trilium 未启用");
  }
  const relativePath = normalizeDocBrowserPath(inputPath);
  const client = createTriliumClient(config.tools.trilium);
  const noteId = triliumNoteIdFromBrowserPath(relativePath);
  const notes = await client.listChildren(noteId);
  const entries = notes
    .map((note) => {
      const kind = triliumNoteKind(note);
      return {
        name: note.title || note.noteId,
        path: triliumChildBrowserPath(relativePath, note.noteId),
        kind,
        // Trilium 的递归计数要走 N 次 HTTP，这里只给直接子节点数：
        // 足够回答「这个节点下面有没有东西」，不值得为精确值拖慢整页。
        ...(kind === "directory" ? { count: note.childNoteIds?.length ?? 0 } : {}),
      };
    })
    .sort((a, b) => a.kind === b.kind ? a.name.localeCompare(b.name, "zh-CN") : a.kind === "directory" ? -1 : 1);
  return { path: relativePath, entries };
}

async function readTriliumFile(inputPath: string, config: Config): Promise<{
  path: string;
  title?: string;
  content: string;
  supported: boolean;
  kind: "text" | "image" | "unsupported";
}> {
  if (!isTriliumEnabled(config.tools.trilium.enabled, config.tools.trilium.token)) {
    throw new Error("Trilium 未启用");
  }
  const relativePath = normalizeDocBrowserPath(inputPath);
  const noteId = triliumNoteIdFromBrowserPath(relativePath);
  if (!noteId) throw new Error("Missing document path");
  const client = createTriliumClient(config.tools.trilium);
  const note = await client.getNote(noteId);
  const raw = await client.getNoteContent(noteId);
  const preview = triliumContentToPreview(note, raw);
  return { path: relativePath, title: note.title, ...preview };
}

/**
 * 浏览根本身也用 `DocBrowserEntry` 表示：移动端一级列表要和服务端允许的根保持一致，
 * 并且每行右侧要显示篇数，否则用户点进去之前完全不知道这一根是空的还是满的。
 *
 * Trilium 的篇数要递归走 N 次 HTTP，这里不给（`count` 缺省），前端就不画数字。
 */
export async function listDocBrowserRoots(config: Config): Promise<DocBrowserEntry[]> {
  const roots: DocBrowserEntry[] = [];
  for (const root of DOC_BROWSER_ROOTS) {
    roots.push({
      name: root,
      path: root,
      kind: "directory",
      count: await countDocsInDirectory(resolve(getPaths().base, root)),
    });
  }
  if (isTriliumEnabled(config.tools.trilium.enabled, config.tools.trilium.token)) {
    roots.push({ name: "trilium", path: "trilium", kind: "directory" });
  }
  return roots;
}

export async function listDocBrowserEntries(inputPath: string, config: Config): Promise<{ path: string; entries: DocBrowserEntry[] }> {
  if (isTriliumBrowserPath(inputPath)) {
    return listTriliumEntries(inputPath, config);
  }
  const { relativePath, absolutePath } = resolveDocBrowserPath(inputPath);
  const raw = (await readdir(absolutePath, { withFileTypes: true }))
    // `_index.md` 是系统元数据，不属于用户内容（plan §13.2 第 8 条）。
    .filter((entry) => !isSystemMetaFile(entry.name))
    .filter((entry) => entry.isDirectory() || entry.isFile());
  const entries: DocBrowserEntry[] = [];
  for (const entry of raw) {
    const isDirectory = entry.isDirectory();
    entries.push({
      name: entry.name,
      path: `${relativePath}/${entry.name}`.replaceAll("\\", "/"),
      kind: isDirectory ? "directory" : "file",
      // 目录带递归篇数，文件不带：手机上「目录」列表靠这个数量判断值不值得点进去。
      ...(isDirectory ? { count: await countDocsInDirectory(`${absolutePath}/${entry.name}`) } : {}),
    });
  }
  entries.sort((a, b) => a.kind === b.kind ? a.name.localeCompare(b.name, "zh-CN") : a.kind === "directory" ? -1 : 1);
  return { path: relativePath, entries };
}

export async function readDocBrowserFile(inputPath: string, config: Config): Promise<{
  path: string;
  title?: string;
  content: string;
  supported: boolean;
  kind: "text" | "image" | "unsupported";
}> {
  if (isTriliumBrowserPath(inputPath)) {
    return readTriliumFile(inputPath, config);
  }
  const { relativePath, absolutePath } = resolveDocBrowserPath(inputPath);
  if (isImageFile(absolutePath)) {
    const mimeType = IMAGE_MIME_BY_EXT[extname(absolutePath).toLowerCase()];
    if (!mimeType) return { path: relativePath, content: "暂不支持预览", supported: false, kind: "unsupported" };
    const buffer = await readFile(absolutePath);
    return { path: relativePath, content: `data:${mimeType};base64,${buffer.toString("base64")}`, supported: true, kind: "image" };
  }
  if (!isTextFile(absolutePath)) {
    return { path: relativePath, content: "暂不支持预览", supported: false, kind: "unsupported" };
  }
  return { path: relativePath, content: await readFile(absolutePath, "utf-8"), supported: true, kind: "text" };
}

export async function writeDocBrowserFile(inputPath: string, content: string): Promise<void> {
  if (isTriliumBrowserPath(inputPath)) {
    throw new Error("Trilium 笔记为只读，不能在此编辑");
  }
  const { relativePath, absolutePath } = resolveDocBrowserPath(inputPath);
  const root = relativePath.split("/").filter(Boolean)[0] ?? "";
  if (READ_ONLY_DOC_ROOTS.has(root)) {
    throw new Error("蒸馏摘要是 AI 生成的派生物，只能由 Agent 的 distill 工具重算，不能手工编辑");
  }
  await writeFile(absolutePath, content, "utf-8");
}
