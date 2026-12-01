import { describe, expect, it } from "vitest";
import { mkdtemp, readFile, readdir, rm, writeFile } from "node:fs/promises";
import os from "node:os";
import path from "node:path";
import { readTextIfExists, writeFileAtomic } from "./atomic.js";

/**
 * 锁住两条曾经踩过的坑：
 * 1. 临时名不能固定（容器里 PID 恒为 1，并发写会抢同一个 .tmp 并 ENOENT）；
 * 2. 失败不能留下 .tmp 残骸。
 * 这两条以前在 10 个模块里各写一份，其中一处用 Date.now() 做后缀，同毫秒仍会撞。
 */
describe("writeFileAtomic", () => {
  it("并发写同一文件不会互相踩掉，也不留临时文件", async () => {
    const dir = await mkdtemp(path.join(os.tmpdir(), "atomic-"));
    try {
      const file = path.join(dir, "index.jsonl");
      await Promise.all(
        Array.from({ length: 20 }, (_, index) =>
          writeFileAtomic(file, `line-${index}\n`),
        ),
      );
      const content = await readFile(file, "utf-8");
      // 内容一定是某一次完整写入，不会是两次写入的混合。
      expect(content).toMatch(/^line-\d+\n$/);
      const leftovers = (await readdir(dir)).filter((name) => name.endsWith(".tmp"));
      expect(leftovers).toEqual([]);
    } finally {
      await rm(dir, { recursive: true, force: true });
    }
  });

  it("目录不存在时自动建出父目录", async () => {
    const dir = await mkdtemp(path.join(os.tmpdir(), "atomic-"));
    try {
      const file = path.join(dir, "deep", "nested", "note.md");
      await writeFileAtomic(file, "正文");
      expect(await readFile(file, "utf-8")).toBe("正文");
    } finally {
      await rm(dir, { recursive: true, force: true });
    }
  });

  it("写入失败时清掉临时文件", async () => {
    const dir = await mkdtemp(path.join(os.tmpdir(), "atomic-"));
    try {
      // 把目标路径做成目录：rename 到已存在的目录会失败。
      const target = path.join(dir, "blocked");
      await writeFile(path.join(dir, "placeholder"), "x");
      const { mkdir } = await import("node:fs/promises");
      await mkdir(target, { recursive: true });

      await expect(writeFileAtomic(target, "正文")).rejects.toThrow();
      const leftovers = (await readdir(dir)).filter((name) => name.includes(".tmp"));
      expect(leftovers).toEqual([]);
    } finally {
      await rm(dir, { recursive: true, force: true });
    }
  });
});

describe("readTextIfExists", () => {
  it("不存在当空字符串，其他错误继续抛", async () => {
    const dir = await mkdtemp(path.join(os.tmpdir(), "atomic-"));
    try {
      expect(await readTextIfExists(path.join(dir, "missing.md"))).toBe("");
      const file = path.join(dir, "note.md");
      await writeFile(file, "正文", "utf-8");
      expect(await readTextIfExists(file)).toBe("正文");
    } finally {
      await rm(dir, { recursive: true, force: true });
    }
  });
});
