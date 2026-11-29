import { describe, expect, it } from "vitest";
import { EMPTY_PROFILE, namesFromProfile, profileField, profileWithName } from "./profile.js";

describe("profile 字段解析", () => {
  it("空字段不跨行吃掉下一行", () => {
    // 这正是「已经有这个人」误报的来源：昵称为空时，
    // `\s*` 会跨过换行把 `- 简称：` 当成昵称的值。
    const markdown = EMPTY_PROFILE;
    expect(profileField(markdown, "昵称")).toBe("");
    expect(profileField(markdown, "简称")).toBe("");
    expect(profileField(markdown, "关系")).toBe("");
  });

  it("只填空字段时不会产生幽灵名字", () => {
    const markdown = profileWithName(EMPTY_PROFILE, "楠楠");
    const names = namesFromProfile(markdown);
    expect(names).toEqual({ name: "楠楠", nicknames: [], shortNames: [] });
  });

  it("正常字段仍然解析正确", () => {
    const markdown = [
      "## 基本信息",
      "- 称呼：徐悠洛",
      "- 昵称：洛洛、小徐",
      "- 简称：洛",
      "- 关系：朋友",
      "",
    ].join("\n");
    expect(namesFromProfile(markdown)).toEqual({
      name: "徐悠洛",
      nicknames: ["洛洛", "小徐"],
      shortNames: ["洛"],
    });
  });

  it("有值字段之间相邻时也不会串行", () => {
    const markdown = ["- 称呼：阿宁", "- 昵称：宁宁", "- 简称：", "- 关系：同事"].join("\n");
    expect(profileField(markdown, "简称")).toBe("");
    expect(profileField(markdown, "关系")).toBe("同事");
  });
});
