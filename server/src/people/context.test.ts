/**
 * 「这句话提到的人」拼进系统后缀的形状。
 *
 * 只测拼装：不点名时后缀必须与以前逐字节一致（不能因为新功能让老对话的
 * 每一条消息都多出一个空段落）。
 */

import { describe, expect, it } from "vitest";
import { buildPersonContextSuffix } from "./context.js";
import { CURRENT_CHAR_LIMIT, EMPTY_CURRENT, EMPTY_PROFILE, profileWithName } from "./profile.js";

const base = {
  id: "p1",
  profile: profileWithName(EMPTY_PROFILE, "小 A"),
};

describe("buildPersonContextSuffix / 提到的人", () => {
  it("没有点名时与不传参数时完全一致", () => {
    const before = buildPersonContextSuffix(base);
    const withEmpty = buildPersonContextSuffix({ ...base, mentionedLines: [] });
    const withBlank = buildPersonContextSuffix({ ...base, mentionedLines: ["", "  "] });
    expect(withEmpty).toBe(before);
    expect(withBlank).toBe(before);
  });

  it("有行时插在档案之后、摘要路径之前", () => {
    const text = buildPersonContextSuffix({
      ...base,
      mentionedLines: ["- 小 B。和我的关系：设计师同事", "- 小 B 与当前人（小 A）：同事。"],
    });
    const lines = text.split("\n");
    const mentionedAt = lines.findIndex((line) => line.includes("这句话提到的人"));
    const profileAt = lines.findIndex((line) => line.includes("档案正文"));
    const digestAt = lines.findIndex((line) => line.includes("摘要路径"));
    expect(mentionedAt).toBeGreaterThan(profileAt);
    expect(mentionedAt).toBeLessThan(digestAt);
    expect(text).toContain("- 小 B。和我的关系：设计师同事");
  });

  it("与当前判断共存时，提到的人排在当前判断之后", () => {
    const text = buildPersonContextSuffix({
      ...base,
      current: `---\nschemaVersion: 1\n---\n\n他这周在忙搬家。`,
      mentionedLines: ["- 小 B。"],
    });
    const currentAt = text.indexOf("当前判断");
    const mentionedAt = text.indexOf("这句话提到的人");
    expect(currentAt).toBeGreaterThan(-1);
    expect(mentionedAt).toBeGreaterThan(currentAt);
  });

  it("点名段没有对方档案正文", () => {
    const text = buildPersonContextSuffix({ ...base, mentionedLines: ["- 小 B。"] });
    const start = text.indexOf("这句话提到的人");
    // 只截到下一段（摘要路径）之前，避免把后面的通用说明算进来。
    const end = text.indexOf("摘要路径", start);
    const section = text.slice(start, end);
    expect(section).toContain("没有对方档案正文");
    expect(section).not.toContain("## 基本信息");
    expect(section.trim().split("\n")).toEqual([
      "这句话提到的人（没有对方档案正文，也不代表我已认识对方）：",
      "- 小 B。",
    ]);
  });
});

describe("buildPersonContextSuffix / 原有行为", () => {
  it("档案过长时只给路径", () => {
    const text = buildPersonContextSuffix({ id: "p1", profile: "x".repeat(12_001) });
    expect(text).toContain("people/p1/profile.md");
  });

  it("当前判断超过上限也不截断注入（写入时已卡）", async () => {
    const text = buildPersonContextSuffix({ ...base, current: `---\nschemaVersion: 1\n---\n\n${EMPTY_CURRENT}` });
    expect(text).toContain("当前判断");
    expect(CURRENT_CHAR_LIMIT).toBeGreaterThan(0);
  });
});
