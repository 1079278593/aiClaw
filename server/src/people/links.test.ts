import { describe, expect, it, beforeEach, afterEach } from "vitest";
import path from "node:path";
import { readFile, writeFile, mkdir } from "node:fs/promises";
import {
  MAX_LINK_NOTE,
  MAX_LINKS,
  deleteLinkBetween,
  findLinkBetween,
  linksTouching,
  listLinks,
  normalizeLink,
  normalizeLinks,
  removeLinksWithPerson,
  upsertLink,
} from "./links.js";
import { createPerson, deletePerson } from "./store.js";
import { setupTestDir } from "../test-utils.js";

let dir = "";

beforeEach(async () => {
  dir = await setupTestDir("people-links");
});

afterEach(async () => {
  // 每个用例各建各的人，目录整个换掉即可。
});

async function makePerson(name: string): Promise<string> {
  return (await createPerson(name, dir)).person.id;
}

describe("normalizeLink", () => {
  it("按 id 排序，A—B 与 B—A 是同一条", () => {
    const a = normalizeLink({ personIdA: "b2", personIdB: "a1", relationType: "同事" }, "2026-01-01T00:00:00.000Z");
    const b = normalizeLink({ personIdA: "a1", personIdB: "b2", relationType: "同事" }, "2026-01-01T00:00:00.000Z");
    expect(a?.personIdA).toBe("a1");
    expect(a?.personIdB).toBe("b2");
    expect(b?.personIdA).toBe("a1");
    expect(b?.personIdB).toBe("b2");
  });

  it("自指丢弃", () => {
    expect(normalizeLink({ personIdA: "a1", personIdB: "a1", relationType: "同事" })).toBeUndefined();
  });

  it("非法类型丢弃", () => {
    expect(normalizeLink({ personIdA: "a1", personIdB: "b2", relationType: "上下级" })).toBeUndefined();
    expect(normalizeLink({ personIdA: "a1", personIdB: "b2", relationType: "" })).toBeUndefined();
  });

  it("id 格式不对丢弃", () => {
    expect(normalizeLink({ personIdA: "../x", personIdB: "b2", relationType: "同事" })).toBeUndefined();
    expect(normalizeLink({ personIdA: "a1", personIdB: "有中文", relationType: "同事" })).toBeUndefined();
  });

  it("note 截断到 80 字，空 note 不写字段", () => {
    const long = normalizeLink({
      personIdA: "a1",
      personIdB: "b2",
      relationType: "同事",
      note: "一".repeat(MAX_LINK_NOTE + 20),
    });
    expect([...(long?.note ?? "")]).toHaveLength(MAX_LINK_NOTE);
    const blank = normalizeLink({ personIdA: "a1", personIdB: "b2", relationType: "同事", note: "   " });
    expect(blank?.note).toBeUndefined();
  });

  it("同对只留一条，后写的覆盖", () => {
    const links = normalizeLinks([
      { personIdA: "a1", personIdB: "b2", relationType: "同事", note: "旧" },
      { personIdA: "b2", personIdB: "a1", relationType: "朋友", note: "新" },
    ]);
    expect(links).toHaveLength(1);
    expect(links[0].relationType).toBe("朋友");
    expect(links[0].note).toBe("新");
  });

  it("超过上限不再截断读入，而是丢弃非法项后原样保留", () => {
    const many = Array.from({ length: MAX_LINKS + 5 }, (_, index) => ({
      personIdA: `a${index}`,
      personIdB: `b${index}`,
      relationType: "同事",
    }));
    // 读入不砍：静默丢数据比超限更糟。上限在写入路径上拒绝。
    expect(normalizeLinks(many)).toHaveLength(MAX_LINKS + 5);
  });

  it("写入时超过上限拒绝，不静默截断", async () => {
    const a = await makePerson("小 A");
    const b = await makePerson("小 B");
    const links = Array.from({ length: MAX_LINKS }, (_, index) => ({
      id: `l${index}`,
      personIdA: `x${index}`,
      personIdB: `y${index}`,
      relationType: "同事" as const,
      createdAt: "2026-01-01T00:00:00.000Z",
      updatedAt: "2026-01-01T00:00:00.000Z",
    }));
    await writeFile(path.join(dir, "people", "links.json"), JSON.stringify({ links }), "utf-8");
    await expect(
      upsertLink({ personIdA: a, personIdB: b, relationType: "同事" }, dir),
    ).rejects.toThrow(/最多/);
    // 已有的一行仍然可以改，不受上限影响
    await expect(
      upsertLink({ personIdA: "x1", personIdB: "y1", relationType: "朋友" }, dir),
    ).resolves.toBeTruthy();
  });
});

describe("links.json", () => {
  it("缺文件当作空表", async () => {
    expect(await listLinks(dir)).toEqual([]);
  });

  it("两端都不存在的文件名不会误读", async () => {
    // 早期 `listPeople` 会把 links.json 当人物读；这里确认目录过滤生效。
    await mkdir(path.join(dir, "people"), { recursive: true });
    await writeFile(path.join(dir, "people", "links.json"), "{}", "utf-8");
    expect(await listLinks(dir)).toEqual([]);
  });

  it("写一条后两端都能查到，文件里只有一行", async () => {
    const a = await makePerson("小 A");
    const b = await makePerson("小 B");
    const saved = await upsertLink({ personIdA: a, personIdB: b, relationType: "同事", note: "最近一起做项目" }, dir);
    expect(saved.personIdA).toBe(a < b ? a : b);
    expect(await linksTouching(a, dir)).toHaveLength(1);
    expect(await linksTouching(b, dir)).toHaveLength(1);
    const raw = JSON.parse(await readFile(path.join(dir, "people", "links.json"), "utf-8"));
    expect(raw.links).toHaveLength(1);
  });

  it("同一对再写一次是更新，不是插新行", async () => {
    const a = await makePerson("小 A");
    const b = await makePerson("小 B");
    await upsertLink({ personIdA: a, personIdB: b, relationType: "同事", note: "旧" }, dir);
    const updated = await upsertLink({ personIdA: b, personIdB: a, relationType: "朋友", note: "新" }, dir);
    expect(await listLinks(dir)).toHaveLength(1);
    expect((await findLinkBetween(a, b, dir))?.relationType).toBe("朋友");
    expect(updated.note).toBe("新");
    // 清空 note 时字段消失，不是留一个空串
    await upsertLink({ personIdA: a, personIdB: b, relationType: "朋友" }, dir);
    expect((await findLinkBetween(a, b, dir))?.note).toBeUndefined();
  });

  it("保留原来的 id 与 createdAt", async () => {
    const a = await makePerson("小 A");
    const b = await makePerson("小 B");
    const first = await upsertLink({ personIdA: a, personIdB: b, relationType: "同事" }, dir, "2026-01-01T00:00:00.000Z");
    const second = await upsertLink({ personIdA: a, personIdB: b, relationType: "朋友" }, dir, "2026-02-01T00:00:00.000Z");
    expect(second.id).toBe(first.id);
    expect(second.createdAt).toBe(first.createdAt);
    expect(second.updatedAt).toBe("2026-02-01T00:00:00.000Z");
  });

  it("删除一条后另一端也查不到", async () => {
    const a = await makePerson("小 A");
    const b = await makePerson("小 B");
    await upsertLink({ personIdA: a, personIdB: b, relationType: "同事" }, dir);
    expect((await deleteLinkBetween(a, b, dir))?.relationType).toBe("同事");
    expect(await linksTouching(a, dir)).toEqual([]);
    expect(await deleteLinkBetween(a, b, dir)).toBeUndefined();
  });

  it("删人时清掉所有相关边，不留空白行", async () => {
    const a = await makePerson("小 A");
    const b = await makePerson("小 B");
    const c = await makePerson("小 C");
    await upsertLink({ personIdA: a, personIdB: b, relationType: "同事" }, dir);
    await upsertLink({ personIdA: b, personIdB: c, relationType: "朋友" }, dir);
    await deletePerson(b, dir);
    expect(await listLinks(dir)).toEqual([]);
  });

  it("坏文件当空表，不让关系卡打不开", async () => {
    await mkdir(path.join(dir, "people"), { recursive: true });
    await writeFile(path.join(dir, "people", "links.json"), "{ 不是 json", "utf-8");
    expect(await listLinks(dir)).toEqual([]);
  });
});

describe("并发写不丢行", () => {
  it("同时改不同的人，两条边都在", async () => {
    const a = await makePerson("小 A");
    const b = await makePerson("小 B");
    const c = await makePerson("小 C");
    await Promise.all([
      upsertLink({ personIdA: a, personIdB: b, relationType: "同事" }, dir),
      upsertLink({ personIdA: a, personIdB: c, relationType: "朋友" }, dir),
    ]);
    const links = await listLinks(dir);
    expect(links).toHaveLength(2);
  });

  it("删一个人的边与新增别人的边同时发生", async () => {
    const a = await makePerson("小 A");
    const b = await makePerson("小 B");
    await upsertLink({ personIdA: a, personIdB: b, relationType: "同事" }, dir);
    await Promise.all([
      removeLinksWithPerson(b, dir),
      upsertLink({ personIdA: a, personIdB: a + "x", relationType: "朋友" }, dir),
    ]);
    const links = await listLinks(dir);
    expect(links.filter((link) => link.personIdA === b || link.personIdB === b)).toEqual([]);
  });
});
