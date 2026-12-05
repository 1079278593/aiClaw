import { describe, expect, it } from "vitest";
import { EMPTY_PROFILE, profileWithName } from "./profile.js";
import {
  factsFromBasicSection,
  identityFromProfileMarkdown,
  renderBasicSection,
  replaceBasicSection,
} from "./profile-meta.js";
import type { Person } from "./store.js";
import { getTestDir } from "../config/paths.js";
import { createPerson, getPersonRecord, readPerson, updatePersonMeta } from "./store.js";
import { readFile } from "node:fs/promises";
import path from "node:path";

const basePerson = (over: Partial<Person> = {}): Person => ({
  id: "x",
  name: "阿宁",
  nicknames: [],
  shortNames: [],
  createdAt: "",
  updatedAt: "",
  ...over,
});

describe("profile-meta", () => {
  it("renderBasicSection 带上称呼与关系", () => {
    const block = renderBasicSection(basePerson({ nicknames: ["宁宁"], relation: "同事", location: "上海", role: "产品" }));
    expect(block).toContain("- 称呼：阿宁");
    expect(block).toContain("- 关系：同事");
    expect(block).toContain("- 所在：上海");
  });

  it("replaceBasicSection 保留后续栏目", () => {
    const md = `${EMPTY_PROFILE}\n`;
    const next = replaceBasicSection(md, "## 基本信息\n- 称呼：新名\n");
    expect(next).toContain("## 资料");
    expect(next).toContain("- 称呼：新名");
  });

  it("自定义 facts 渲染进基本信息，且不重复占固定槽位", () => {
    const person = basePerson({
      relation: "同事",
      facts: [
        { key: "猫", value: "叫豆豆" },
        { key: "生日", value: "3 月" }, // 固定槽位，应被跳过
      ],
    });
    const block = renderBasicSection(person);
    expect(block).toContain("- 猫：叫豆豆");
    expect(block.match(/^- 生日：/gm) ?? []).toHaveLength(1);
  });

  it("档案 → 字段视图：自定义行进 facts，固定槽位进对应字段", () => {
    const md = [
      "## 基本信息",
      "- 称呼：阿宁",
      "- 关系：同事",
      "- 生日：3 月 2 日",
      "- 猫：叫豆豆",
      "",
      "## 资料",
      "",
      "无",
    ].join("\n");
    const identity = identityFromProfileMarkdown(md);
    expect(identity.relation).toBe("同事");
    expect(identity.birthday).toBe("3 月 2 日");
    expect(factsFromBasicSection(md)).toEqual([{ key: "猫", value: "叫豆豆" }]);
  });

  it("人物事实只有 profile.md 一份：meta 里不再存名称、关系", async () => {
    const dir = getTestDir();
    const { person } = await createPerson("阿宁", dir);
    await updatePersonMeta(person.id, { relation: "同事", birthday: "3 月 2 日" }, dir);

    const meta = JSON.parse(
      await readFile(path.join(dir, "people", person.id, "meta.json"), "utf-8"),
    ) as Record<string, unknown>;
    // meta 只放档案之外的东西。
    expect(meta.relation).toBeUndefined();
    expect(meta.birthday).toBeUndefined();
    expect(meta.name).toBeUndefined();
    expect(meta.id).toBe(person.id);

    // 事实在档案里，读出来是字段视图。
    const reread = await readPerson(person.id, dir);
    expect(reread.name).toBe("阿宁");
    expect(reread.relation).toBe("同事");
    expect(reread.birthday).toBe("3 月 2 日");
  });

  it("改档案就是改事实：不需要任何同步步骤", async () => {
    const dir = getTestDir();
    const { person } = await createPerson("阿宁", dir);
    // 模拟模型用 write/edit 工具直接改 profile.md（不经过 saveProfileDocument）。
    const file = path.join(dir, "people", person.id, "profile.md");
    const raw = await readFile(file, "utf-8");
    const edited = raw.replace("- 关系：", "- 关系：大学同学").replace("- 生日：", "- 生日：5 月 1 日");
    await (await import("../atomic.js")).writeFileAtomic(file, edited);

    // 下一次读，直接看到新值；没有任何东西需要「同步」。
    const reread = await readPerson(person.id, dir);
    expect(reread.relation).toBe("大学同学");
    expect(reread.birthday).toBe("5 月 1 日");

    const record = await getPersonRecord(person.id, dir);
    expect(record.person.relation).toBe("大学同学");
  });

  it("只改一个字段不会抹掉档案里其它字段", async () => {
    const dir = getTestDir();
    const { person } = await createPerson("阿宁", dir);
    await updatePersonMeta(
      person.id,
      { relation: "同事", birthday: "3 月 2 日", contact: "微信 aning", facts: [{ key: "猫", value: "叫豆豆" }] },
      dir,
    );
    await updatePersonMeta(person.id, { location: "杭州" }, dir);

    const reread = await readPerson(person.id, dir);
    expect(reread.relation).toBe("同事");
    expect(reread.birthday).toBe("3 月 2 日");
    expect(reread.contact).toBe("微信 aning");
    expect(reread.facts).toEqual([{ key: "猫", value: "叫豆豆" }]);
    expect(reread.location).toBe("杭州");
  });

  it("空档案里也能读到空字段而不是旧值", async () => {
    const dir = getTestDir();
    const { person } = await createPerson("阿宁", dir);
    const file = path.join(dir, "people", person.id, "profile.md");
    await (await import("../atomic.js")).writeFileAtomic(
      file,
      profileWithName(EMPTY_PROFILE, "阿宁"),
    );
    const reread = await readPerson(person.id, dir);
    expect(reread.relation).toBeUndefined();
    expect(reread.birthday).toBeUndefined();
  });
});
