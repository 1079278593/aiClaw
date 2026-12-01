import { randomBytes } from "node:crypto";
import { mkdir, readFile, rename, rm, writeFile } from "node:fs/promises";
import path from "node:path";

/**
 * 原子写：先写同目录下的临时文件，再 `rename` 覆盖目标。
 *
 * `rename` 在同一文件系统内是原子的，所以读者要么看到旧内容，要么看到新内容，
 * 永远不会读到写了一半的文件。这一点对本项目是刚需：索引、记忆、提案、
 * 心得都在被「进程写 + 另一个请求读」同时访问。
 *
 * **临时名必须每次唯一。** 踩过的坑：原来用 `${file}.${process.pid}.tmp`，
 * 容器里 PID 恒为 1，同一进程内的并发写会抢同一个临时文件——前一个 `rename`
 * 把它移走后，后一个 `rename` 直接 ENOENT，表现为「写入报错」且目标文件被写成
 * 0 字节。`Date.now()` 同理，同一毫秒内的两次写仍会撞。
 *
 * 所以这里用「pid + 随机十六进制」，两者都不承担唯一性，合起来够用。
 */
export async function writeFileAtomic(file: string, content: string | Uint8Array): Promise<void> {
  await mkdir(path.dirname(file), { recursive: true });
  const tmp = `${file}.${process.pid}-${randomBytes(6).toString("hex")}.tmp`;
  try {
    await writeFile(tmp, content);
    await rename(tmp, file);
  } catch (error) {
    // 失败时清掉临时文件，否则失败一次就在数据目录里留一颗地雷。
    await rm(tmp, { force: true }).catch(() => undefined);
    throw error;
  }
}

/**
 * 读文本文件，不存在就当空字符串。
 *
 * 数据目录里大量文件是「首次写入前不存在」的（记忆层、摘要、对话状态），
 * 调用方绝大多数只关心内容，不关心是不是第一次。需要区分 ENOENT 的地方
 * 自己 `readFile`，不要用这个函数。
 */
export async function readTextIfExists(file: string): Promise<string> {
  try {
    return await readFile(file, "utf-8");
  } catch (error) {
    if ((error as NodeJS.ErrnoException).code === "ENOENT") return "";
    throw error;
  }
}
