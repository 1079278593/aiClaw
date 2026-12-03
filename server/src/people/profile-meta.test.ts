import { describe, expect, it } from "vitest";
import { EMPTY_PROFILE, profileWithName } from "./profile.js";
import { replaceBasicSection, renderBasicSection, syncProfileBasics } from "./profile-meta.js";
import type { Person } from "./store.js";
import { getTestDir } from "../config/paths.js";
import { createPerson } from "./store.js";
import { readFile } from "node:fs/promises";
import path from "node:path";

describe("profile-meta", () => {
  it("renderBasicSection 带上称呼与关系", () => {
    const person: Person = {
      id: "x",
      name: "阿宁",
      nicknames: ["宁宁"],
      shortNames: [],
      relation: "同事",
      location: "上海",
      role: "产品",
      createdAt: "",
      updatedAt: "",
    };
    const block = renderBasicSection(person);
    expect(block).toContain("- 称呼：阿宁");
    expect(block).toContain("- 关系：同事");
    expect(block).toContain("- 所在：上海");
  });

  it("replaceBasicSection 保留后续栏目", () => {
    const md = `${EMPTY_PROFILE}\n`;
    const next = replaceBasicSection(md, "## 基本信息\n- 称呼：新名\n");
    expect(next).toContain("## 个人资料");
    expect(next).toContain("- 称呼：新名");
  });

  it("syncProfileBasics 写回档案且保留如何认识", async () => {
    const dir = getTestDir();
    const { person } = await createPerson("测试", dir);
    const withHow = profileWithName(EMPTY_PROFILE, "测试").replace(
      "- 如何认识：",
      "- 如何认识：展会",
    );
    const { writeFileAtomic } = await import("../atomic.js");
    await writeFileAtomic(path.join(dir, "people", person.id, "profile.md"), withHow);
    const next = { ...person, relation: "朋友", role: "设计" };
    await syncProfileBasics(person.id, next, dir);
    const saved = await readFile(path.join(dir, "people", person.id, "profile.md"), "utf-8");
    expect(saved).toContain("- 关系：朋友");
    expect(saved).toContain("- 如何认识：展会");
    expect(saved).toContain("- 身份或工作：设计");
  });
});