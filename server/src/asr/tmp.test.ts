import { mkdtemp, readdir, rm, stat, utimes, writeFile, mkdir } from "node:fs/promises";
import os from "node:os";
import path from "node:path";
import { afterEach, beforeEach, describe, expect, it } from "vitest";
import { AsrTmpError, dropClip, readClip, storeClip, sweepExpired } from "./tmp.js";

let dir: string;
let previous: string | undefined;

beforeEach(async () => {
  dir = await mkdtemp(path.join(os.tmpdir(), "asr-tmp-test-"));
  previous = process.env.AICLAW_DATA_DIR;
  // getPaths() 读 AICLAW_DATA_DIR 决定 base，测试里指到临时目录。
  process.env.AICLAW_DATA_DIR = dir;
});

afterEach(async () => {
  if (previous === undefined) delete process.env.AICLAW_DATA_DIR;
  else process.env.AICLAW_DATA_DIR = previous;
  await rm(dir, { recursive: true, force: true });
});

const payload = (size = 64) => Buffer.alloc(size, 7);

describe("storeClip / readClip / dropClip", () => {
  it("存进去能读回来，且 id 是 16 位十六进制", async () => {
    const clip = await storeClip(payload(128), ".m4a", "audio/mp4");
    expect(clip.id).toMatch(/^[a-f0-9]{16}$/);
    expect(clip.ext).toBe(".m4a");
    const read = await readClip(clip.id);
    expect(read?.data.length).toBe(128);
    expect(read?.ext).toBe(".m4a");
  });

  it("删除后读不到", async () => {
    const clip = await storeClip(payload(), ".wav", "audio/wav");
    await dropClip(clip.id);
    expect(await readClip(clip.id)).toBeNull();
  });

  it("删除不存在的 id 不抛错", async () => {
    await expect(dropClip("0123456789abcdef")).resolves.toBeUndefined();
  });

  it("拒绝路径穿越的 id", async () => {
    expect(await readClip("../../etc/passwd")).toBeNull();
    expect(await readClip("0123456789abcdeZ")).toBeNull();
  });

  it("空音频被拒绝", async () => {
    await expect(storeClip(Buffer.alloc(0), ".m4a", "audio/mp4")).rejects.toBeInstanceOf(AsrTmpError);
  });

  it("超过 25MB 被拒绝", async () => {
    await expect(storeClip(Buffer.alloc(25 * 1024 * 1024 + 1), ".m4a", "audio/mp4")).rejects.toBeInstanceOf(
      AsrTmpError,
    );
  });

  it("奇怪的后缀被替换成 .bin，不会写出目录外的文件", async () => {
    const clip = await storeClip(payload(), ".m4a/../../evil", "audio/mp4");
    expect(clip.ext).toBe(".bin");
    const names = await readdir(path.join(dir, "asr-tmp"));
    expect(names.every((name) => !name.includes("/"))).toBe(true);
  });
});

describe("sweepExpired", () => {
  it("清掉超过 TTL 的文件，保留新的", async () => {
    const old = await storeClip(payload(), ".m4a", "audio/mp4");
    const fresh = await storeClip(payload(), ".m4a", "audio/mp4");
    const oldPath = path.join(dir, "asr-tmp", `${old.id}.m4a`);
    const past = new Date(Date.now() - 60 * 60 * 1000);
    await utimes(oldPath, past, past);

    const removed = await sweepExpired(10 * 60 * 1000);
    expect(removed).toBe(1);
    expect(await readClip(old.id)).toBeNull();
    expect(await readClip(fresh.id)).not.toBeNull();
  });

  it("目录不存在时返回 0，不抛错", async () => {
    await rm(path.join(dir, "asr-tmp"), { recursive: true, force: true });
    expect(await sweepExpired(1000)).toBe(0);
  });

  it("忽略目录里不认识的杂项文件", async () => {
    const asrDir = path.join(dir, "asr-tmp");
    await mkdir(asrDir, { recursive: true });
    const junk = path.join(asrDir, "readme.txt");
    await writeFile(junk, "x");
    const past = new Date(Date.now() - 60 * 60 * 1000);
    await utimes(junk, past, past);
    expect(await sweepExpired(1000)).toBe(0);
    expect((await stat(junk)).isFile()).toBe(true);
  });
});
