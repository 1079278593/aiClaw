import { mkdtemp, rm, writeFile, mkdir } from "node:fs/promises";
import { tmpdir } from "node:os";
import path from "node:path";
import { afterEach, describe, expect, it } from "vitest";
import { createProposal, readPendingDetail, frontMatterOf, reflectionBodyOnly } from "./store.js";

/**
 * `readPendingDetail` 的口径守卫。
 *
 * 曾经的 bug：`base.md` 存的是**目标文件原文**（含 front matter），
 * `proposed.md` 只存正文。两边直接对比，界面上把 title / occurredAt /
 * createdAt / updatedAt 全标成「删除」——用户明明只是想在开头加一行。
 *
 * 这几条断言盯的就是「base 与 proposed 必须同口径」。
 */

const dirs: string[] = [];

async function tempUserDir(): Promise<string> {
  const dir = await mkdtemp(path.join(tmpdir(), "aiclaw-pending-"));
  dirs.push(dir);
  return dir;
}

afterEach(async () => {
  await Promise.all(dirs.splice(0).map((dir) => rm(dir, { recursive: true, force: true })));
});

const FRONT_MATTER = [
  "---",
  "title: 认知偏差",
  "occurredAt: 2026-12-01T09:00:00.000Z",
  "context: 日常",
  "createdAt: 2026-12-01T09:00:00.000Z",
  "updatedAt: 2026-12-02T09:00:00.000Z",
  "---",
  "",
].join("\n");

const OLD_BODY = "原来的第一段。\n\n原来的第二段。\n";

describe("readPendingDetail 的对比口径", () => {
  it("reflection 的 base 不含 front matter，与 proposed 同口径", async () => {
    const userDataDir = await tempUserDir();
    const target = "reflections/认知/认知偏差.md";
    await mkdir(path.join(userDataDir, "reflections/认知"), { recursive: true });
    await writeFile(path.join(userDataDir, target), FRONT_MATTER + OLD_BODY, "utf-8");

    const meta = await createProposal({
      target,
      kind: "reflection",
      body: "开头新增的一行。\n\n原来的第一段。\n\n原来的第二段。\n",
      fields: {},
      summary: "开头加一行",
      userDataDir,
    });

    const detail = await readPendingDetail(meta.id, userDataDir);
    expect(detail.base).not.toContain("title:");
    expect(detail.base).not.toContain("updatedAt:");
    expect(detail.base.trim()).toBe(OLD_BODY.trim());
  });

  it("front matter 单独给出去，界面才能说明「这几行不变」", async () => {
    const userDataDir = await tempUserDir();
    const target = "reflections/认知/认知偏差.md";
    await mkdir(path.join(userDataDir, "reflections/认知"), { recursive: true });
    await writeFile(path.join(userDataDir, target), FRONT_MATTER + OLD_BODY, "utf-8");

    const meta = await createProposal({
      target,
      kind: "reflection",
      body: `${OLD_BODY}末尾加的一行。\n`,
      fields: {},
      summary: "末尾加一行",
      userDataDir,
    });

    const detail = await readPendingDetail(meta.id, userDataDir);
    expect(detail.frontMatter).toContain("title: 认知偏差");
    expect(detail.frontMatter.startsWith("---")).toBe(true);
    expect(detail.frontMatter.endsWith("---")).toBe(true);
  });

  it("只往开头和末尾各加一行时，正文不会被判成大量删除", async () => {
    const userDataDir = await tempUserDir();
    const target = "reflections/认知/认知偏差.md";
    await mkdir(path.join(userDataDir, "reflections/认知"), { recursive: true });
    await writeFile(path.join(userDataDir, target), FRONT_MATTER + OLD_BODY, "utf-8");

    const meta = await createProposal({
      target,
      kind: "reflection",
      body: `开头新增的一行。\n${OLD_BODY}末尾新增的一行。\n`,
      fields: {},
      summary: "首尾各加一行",
      userDataDir,
    });

    const detail = await readPendingDetail(meta.id, userDataDir);
    // 正文原样保留：base 里每一行都应该能在 proposed 里找到。
    const proposedLines = new Set(detail.proposed.split("\n"));
    const removed = detail.base
      .split("\n")
      .filter((line) => line.trim() !== "" && !proposedLines.has(line));
    expect(removed, "正文行不该被算成删除").toEqual([]);
  });

  it("doc 仍然对比全文，不剥任何东西", async () => {
    const userDataDir = await tempUserDir();
    const target = "knowledge_base/库/文档.md";
    await mkdir(path.join(userDataDir, "knowledge_base/库"), { recursive: true });
    await writeFile(path.join(userDataDir, target), "# 标题\n\n正文\n", "utf-8");

    const meta = await createProposal({
      target,
      kind: "doc",
      body: "# 标题\n\n正文改过\n",
      fields: {},
      summary: "改正文",
      userDataDir,
    });

    const detail = await readPendingDetail(meta.id, userDataDir);
    expect(detail.base).toContain("# 标题");
    expect(detail.frontMatter).toBe("");
  });
});

describe("front matter 工具函数", () => {
  it("没有 front matter 时返回空串", () => {
    expect(frontMatterOf("正文\n")).toBe("");
  });

  it("frontMatterOf 与 reflectionBodyOnly 拼起来还原原文", () => {
    const raw = FRONT_MATTER + OLD_BODY;
    const fm = frontMatterOf(raw);
    const body = reflectionBodyOnly(raw);
    expect(fm + "\n" + body).toBe(raw);
  });
});
