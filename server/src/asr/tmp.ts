/**
 * ASR 临时音频：客户端上传后暂存，识别成功即删，失败按 TTL 保留供重试。
 *
 * 为什么需要暂存（而不是让客户端自己留着重传）：
 * 识别失败时客户端手里只有内存里的字节，一旦用户退出页面就没了；
 * 服务端留一份 TTL 很短的副本，重试就不用让用户重说一遍。
 *
 * 目录：`<data>/asr-tmp/<id>.<ext>`，不进任何媒体目录，
 * 也不会出现在心得/人物附件里。
 */
import { randomBytes } from "node:crypto";
import { mkdir, readdir, readFile, rm, stat, writeFile } from "node:fs/promises";
import path from "node:path";
import { getPaths } from "../config/paths.js";

const ID_PATTERN = /^[a-f0-9]{16}$/;
const MAX_BYTES = 25 * 1024 * 1024;

export class AsrTmpError extends Error {
  constructor(
    readonly kind: "not_found" | "too_large" | "bad_name",
    message: string,
  ) {
    super(message);
    this.name = "AsrTmpError";
  }
}

function dirOf(): string {
  return path.join(getPaths().base, "asr-tmp");
}

export interface StoredClip {
  id: string;
  ext: string;
  mime: string;
}

/** 存一段音频，返回可重试的 id。 */
export async function storeClip(data: Buffer, ext: string, mime: string): Promise<StoredClip> {
  if (data.length === 0) throw new AsrTmpError("too_large", "音频为空");
  if (data.length > MAX_BYTES) throw new AsrTmpError("too_large", "音频超过 25MB");
  const safeExt = normalizeExt(ext);
  const id = randomBytes(8).toString("hex");
  const dir = dirOf();
  await mkdir(dir, { recursive: true });
  await writeFile(path.join(dir, `${id}${safeExt}`), data);
  return { id, ext: safeExt, mime };
}

/** 读音频。id 只允许 16 位十六进制，杜绝路径穿越。 */
export async function readClip(id: string): Promise<{ data: Buffer; ext: string } | null> {
  const found = await findClip(id);
  if (!found) return null;
  try {
    const data = await readFile(found.path);
    return { data, ext: found.ext };
  } catch {
    return null;
  }
}

/** 识别成功后立刻删除。失败时不动，等 TTL 清理。 */
export async function dropClip(id: string): Promise<void> {
  const found = await findClip(id);
  if (!found) return;
  await rm(found.path, { force: true });
}

/**
 * 清理超过 TTL 的临时音频。
 *
 * 在每次上传/重试时顺手调用，省掉一个常驻定时器：
 * 这个目录只有录音这种低频操作会写入，顺带清理足够。
 */
export async function sweepExpired(ttlMs: number): Promise<number> {
  const dir = dirOf();
  let names: string[];
  try {
    names = await readdir(dir);
  } catch {
    return 0;
  }
  const now = Date.now();
  let removed = 0;
  for (const name of names) {
    const id = name.replace(/\.[^.]+$/, "");
    if (!ID_PATTERN.test(id)) continue;
    const full = path.join(dir, name);
    try {
      const info = await stat(full);
      if (now - info.mtimeMs > ttlMs) {
        await rm(full, { force: true });
        removed += 1;
      }
    } catch {
      // 并发删除/权限问题：跳过，下次再说。
    }
  }
  return removed;
}

async function findClip(id: string): Promise<{ path: string; ext: string } | null> {
  if (!ID_PATTERN.test(id)) return null;
  const dir = dirOf();
  let names: string[];
  try {
    names = await readdir(dir);
  } catch {
    return null;
  }
  const name = names.find((item) => item.startsWith(`${id}.`));
  if (!name) return null;
  return { path: path.join(dir, name), ext: name.slice(id.length) };
}

/** 只保留服务端认可的后缀，且限制长度，避免拿不到 id 的文件名污染目录。 */
function normalizeExt(ext: string): string {
  const lower = ext.trim().toLowerCase();
  if (!/^\.[a-z0-9]{1,5}$/.test(lower)) return ".bin";
  return lower;
}
