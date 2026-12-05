/**
 * 多人命中时的候选与 `get_person_summary`（plan_people_links §7，阶段 2）。
 *
 * 两件事各自的失败都很「安静」：
 * 1. 多命中时静默不注入——用户只会觉得 AI 忽然不认识这个人了。
 * 2. 摘要工具读错了人、或把整篇档案都塞回去——额度被吃光才被发现。
 * 所以两件事都按输出逐字断言。
 */

import { beforeEach, describe, expect, it } from "vitest";
import { setupTestDir } from "../test-utils.js";
import { buildMentionLines } from "./mention.js";
import { buildPersonSummary, createGetPersonSummaryTool, SUMMARY_PROFILE_LIMIT, stripBasicSection } from "./summary.js";
import { resetLabelIndexes } from "./labels.js";
import { createPerson, updatePersonMeta, saveProfileDocument, readPerson, getPersonRecord } from "./store.js";
import { upsertLink } from "./links.js";

let dir = "";

/** 当前档案原文。拼「更长的一份」时要在它后面追加，不能另写一份。 */
async function readPersonProfile(personId: string): Promise<string> {
  return (await getPersonRecord(personId, dir)).profile.trimEnd();
}

beforeEach(async () => {
  dir = await setupTestDir("people-phase2");
  resetLabelIndexes();
});

/**
 * 称呼唯一性在写入端是硬约束（`assertNamesFree`），所以真实的「多命中」
 * 只可能是标签互相包含（「小雨」⊂「小雨点」），或者一句话里点了两个人。
 * 前者可以按「更具体的更长」自动收敛，后者只能交给人选。
 *
 * 这里造的是后者：两个人各有一个**等长**的称呼，一句话里都出现了。
 */
async function twoPeopleSharingLabel() {
  const a = (await createPerson("阿哲", dir)).person.id;
  const b = (await createPerson("林雨", dir)).person.id;
  const c = (await createPerson("苏小满", dir)).person.id;
  await updatePersonMeta(b, { nicknames: ["小雨"] }, dir);
  await updatePersonMeta(c, { nicknames: ["小满"] }, dir);
  resetLabelIndexes();
  return { a, b, c };
}

/** 包含关系的那一种：`小雨` 是 `林雨` 的称呼，也是 `苏小满` 昵称里的子串。 */
async function nestedLabels() {
  const a = (await createPerson("阿哲", dir)).person.id;
  const b = (await createPerson("林雨", dir)).person.id;
  const c = (await createPerson("苏小满", dir)).person.id;
  await updatePersonMeta(b, { nicknames: ["小雨"] }, dir);
  await updatePersonMeta(c, { nicknames: ["小雨点"] }, dir);
  resetLabelIndexes();
  return { a, b, c };
}

describe("buildMentionLines / 多命中", () => {
  it("两个人都在场且都有边：不给 lines，给候选（含名字与边类型）", async () => {
    const { a, b, c } = await twoPeopleSharingLabel();
    await upsertLink({ personIdA: a, personIdB: b, relationType: "同事" }, dir);
    await upsertLink({ personIdA: a, personIdB: c, relationType: "朋友" }, dir);

    // 「小雨和小满」两个等长称呼同时出现，都和我有关系——没有唯一答案。
    const result = await buildMentionLines({ text: "小雨和小满最近怎么样", currentId: a, userDataDir: dir });
    expect(result.lines).toEqual([]);
    expect(result.candidates?.map((item) => item.personId).sort()).toEqual([b, c].sort());
    const named = result.candidates?.find((item) => item.personId === b);
    expect(named?.name).toBe("林雨");
    expect(named?.linkType).toBe("同事");
  });

  it("候选里有边的排前面：多数情况下人想说的就是那一个", async () => {
    const { a, b, c } = await twoPeopleSharingLabel();
    const d = (await createPerson("路人丁", dir)).person.id;
    await updatePersonMeta(d, { nicknames: ["小丁"] }, dir);
    await upsertLink({ personIdA: a, personIdB: b, relationType: "朋友" }, dir);
    await upsertLink({ personIdA: a, personIdB: c, relationType: "同事" }, dir);
    resetLabelIndexes();

    const result = await buildMentionLines({ text: "小雨、小满和小丁最近怎么样", currentId: a, userDataDir: dir });
    // 有边的两个排前面（它们之间谁先谁后取决于目录读取顺序，不断言），无边的垫底。
    expect(result.candidates?.slice(0, 2).map((item) => item.personId).sort()).toEqual([b, c].sort());
    expect(result.candidates?.at(-1)?.personId).toBe(d);
    expect(result.candidates?.at(-1)?.linkType).toBe("");
  });

  it("只有一个和当前人有边时自动认定为那个人，不打扰人", async () => {
    const { a, b } = await twoPeopleSharingLabel();
    await upsertLink({ personIdA: a, personIdB: b, relationType: "伴侣" }, dir);
    const result = await buildMentionLines({ text: "小雨和小满最近怎么样", currentId: a, userDataDir: dir });
    // 两个都命中，但只有 b 有边——唯一答案，不必让人选。
    expect(result.candidates).toBeUndefined();
    expect(result.person?.id).toBe(b);
    expect(result.lines.join("\n")).toContain("伴侣");
  });

  it("包含关系按更具体的称呼收敛（「小雨点」指的是「小雨点」那个人）", async () => {
    const { a, c } = await nestedLabels();
    const result = await buildMentionLines({ text: "小雨点最近怎么样", currentId: a, userDataDir: dir });
    expect(result.person?.id).toBe(c);
    expect(result.candidates).toBeUndefined();
  });

  it("包含关系且更具体的那个没有边、另一个人有边：按有边的算", async () => {
    const { a, b } = await nestedLabels();
    await upsertLink({ personIdA: a, personIdB: b, relationType: "同事" }, dir);
    const result = await buildMentionLines({ text: "小雨点最近怎么样", currentId: a, userDataDir: dir });
    // 第 2 条规则（有边）先于第 3 条（更长）：说「小雨点」时，
    // 我认识的是「小雨」（b），模型该拿到的是我认识的那个人。
    expect(result.person?.id).toBe(b);
  });

  it("选过的人在这句话没写名字时照样认出（「他老婆」）", async () => {
    const { a, b } = await twoPeopleSharingLabel();
    await upsertLink({ personIdA: a, personIdB: b, relationType: "朋友" }, dir);

    const result = await buildMentionLines({
      text: "他说他老婆下周回老家",
      currentId: a,
      chosenId: b,
      userDataDir: dir,
    });
    expect(result.person?.id).toBe(b);
    expect(result.lines.join("\n")).toContain("林雨");
  });

  it("这句话明确写了名字时，名字压过上次选的人", async () => {
    const { a, b, c } = await twoPeopleSharingLabel();
    await upsertLink({ personIdA: a, personIdB: b, relationType: "朋友" }, dir);

    const result = await buildMentionLines({
      text: "苏小满昨天说的那个事",
      currentId: a,
      chosenId: b,
      userDataDir: dir,
    });
    expect(result.person?.id).toBe(c);
  });

  it("选过的人已被删：不报错，这一轮照常没有卡片", async () => {
    const { a } = await twoPeopleSharingLabel();
    const result = await buildMentionLines({
      text: "他说他老婆下周回老家",
      currentId: a,
      chosenId: "goneperson",
      userDataDir: dir,
    });
    expect(result.lines).toEqual([]);
    expect(result.person).toBeUndefined();
  });

  it("选的是当前人自己：不注入自己", async () => {
    const { a } = await twoPeopleSharingLabel();
    const result = await buildMentionLines({ text: "我觉得还行", currentId: a, chosenId: a, userDataDir: dir });
    expect(result.lines).toEqual([]);
  });
});

describe("buildPersonSummary", () => {
  it("给出称呼、关系、身份与正文，并标出与当前人的那条边", async () => {
    const a = (await createPerson("阿哲", dir)).person.id;
    const b = (await createPerson("林雨", dir)).person.id;
    await updatePersonMeta(b, { relation: "同事", role: "产品经理" }, dir);
    await upsertLink({ personIdA: a, personIdB: b, relationType: "同事", note: "同一个组" }, dir);

    const text = await buildPersonSummary(b, { currentPersonId: a, userDataDir: dir });
    expect(text).toContain("称呼：林雨");
    expect(text).toContain("和我的关系：同事");
    expect(text).toContain("身份或工作：产品经理");
    expect(text).toContain("与当前人（阿哲）：同事");
    expect(text).toContain("同一个组");
  });

  it("正文超长时只给 400 字，并指出去哪读全文", async () => {
    const b = (await createPerson("林雨", dir)).person.id;
    const before = await readPersonProfile(b);
    const long = `${before}\n${"长".repeat(SUMMARY_PROFILE_LIMIT + 200)}\n`;
    await saveProfileDocument(b, long, dir);

    const text = await buildPersonSummary(b, { userDataDir: dir });
    expect(text).toContain(`前 ${SUMMARY_PROFILE_LIMIT} 字`);
    expect(text).toContain(`people/${b}/profile.md`);
    // 截断点必须正好落在第 400 个字上：多给会吃额度，少给则模型以为看完了。
    const body = stripBasicSection(await readPersonProfile(b));
    expect(text).toContain([...body].slice(0, SUMMARY_PROFILE_LIMIT).join(""));
  });

  it("基本信息段不重复贴一遍（字段上面已经按语义给了）", async () => {
    const b = (await createPerson("林雨", dir)).person.id;
    await updatePersonMeta(b, { relation: "同学" }, dir);
    const text = await buildPersonSummary(b, { userDataDir: dir });
    expect(text).not.toContain("## 基本信息");
    expect(text).toContain("和我的关系：同学");
  });

  it("二度关系只在显式调用时给出，并排除当前人", async () => {
    const a = (await createPerson("阿哲", dir)).person.id;
    const b = (await createPerson("林雨", dir)).person.id;
    const c = (await createPerson("苏小满", dir)).person.id;
    await upsertLink({ personIdA: a, personIdB: b, relationType: "同事" }, dir);
    await upsertLink({ personIdA: b, personIdB: c, relationType: "邻居" }, dir);

    const text = await buildPersonSummary(b, { currentPersonId: a, userDataDir: dir });
    expect(text).toContain("他/她的其它关系");
    expect(text).toContain("邻居：苏小满");
    // 当前人（a）已经单独给了一行「与当前人」，不在「其它关系」里重复。
    const others = text.slice(text.indexOf("他/她的其它关系"));
    expect(others).not.toContain("阿哲");
  });
});

describe("stripBasicSection", () => {
  it("只去掉基本信息段，后面的栏目保留", () => {
    const markdown = [
      "---",
      "schemaVersion: 1",
      "---",
      "",
      "## 基本信息",
      "- 关系：同事",
      "",
      "## 资料",
      "喜欢爬山。",
    ].join("\n");
    const out = stripBasicSection(markdown);
    expect(out).not.toContain("## 基本信息");
    expect(out).not.toContain("schemaVersion");
    expect(out).toContain("## 资料");
    expect(out).toContain("喜欢爬山。");
  });

  it("没有基本信息段时原样（只去版本头）", () => {
    const out = stripBasicSection("---\nschemaVersion: 1\n---\n\n## 资料\n甲。");
    expect(out).toBe("## 资料\n甲。");
  });
});

describe("get_person_summary 工具", () => {
  it("id 不合法时直接拒绝，不去碰文件系统", async () => {
    const tool = createGetPersonSummaryTool();
    const result = await tool.execute({ personId: "../people" });
    expect(result.isError).toBe(true);
    expect(result.content).toContain("personId 格式不对");
  });

  it("不存在的人返回可读的失败，而不是抛异常", async () => {
    const tool = createGetPersonSummaryTool();
    const result = await tool.execute({ personId: "nosuchid" });
    expect(result.isError).toBe(true);
    expect(result.content).toContain("没有这个人物");
  });

  it("正常返回摘要正文", async () => {
    const b = (await createPerson("林雨", dir)).person.id;
    const tool = createGetPersonSummaryTool();
    const result = await tool.execute({ personId: b });
    expect(result.isError).toBeFalsy();
    expect(result.content).toContain("称呼：林雨");
  });

  it("不会因为工具调用改写档案", async () => {
    const b = (await createPerson("林雨", dir)).person.id;
    const before = await readPerson(b, dir);
    await createGetPersonSummaryTool().execute({ personId: b });
    const after = await readPerson(b, dir);
    expect(after.updatedAt).toBe(before.updatedAt);
  });
});
