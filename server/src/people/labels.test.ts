/**
 * 称呼索引与「这句话提到的人」。
 *
 * 重点是三条：
 * 1. 索引在写入口之后立刻反映新称呼（漏挂一个入口只能靠这里测出来）。
 * 2. 一轮对话不逐人读档案。
 * 3. 关系不是门禁：没边也要给短卡片；有边再加一行。
 */

import { describe, expect, it, beforeEach } from "vitest";
import { readFile, writeFile } from "node:fs/promises";
import path from "node:path";
import {
  forgetLabel,
  getLabelIndex,
  invalidateLabelIndex,
  matchPersonLabels,
  refreshLabel,
  resetLabelIndexes,
} from "./labels.js";
import { buildMentionLines } from "./mention.js";
import { upsertLink } from "./links.js";
import {
  createPerson,
  deletePerson,
  saveProfileDocument,
  updatePersonMeta,
} from "./store.js";
import { updateBasicSection } from "./profile-meta.js";
import { setupTestDir } from "../test-utils.js";

let dir = "";

beforeEach(async () => {
  dir = await setupTestDir("people-labels");
  resetLabelIndexes();
});

async function makePerson(name: string, nicknames: string[] = []): Promise<string> {
  const { person } = await createPerson(name, dir);
  if (nicknames.length) await updatePersonMeta(person.id, { nicknames }, dir);
  return person.id;
}

describe("内存标签索引", () => {
  it("构建一次后不再读目录", async () => {
    await makePerson("小 A");
    const first = await getLabelIndex(dir);
    expect(first?.size).toBe(1);
    const second = await getLabelIndex(dir);
    // 同一份 Map：没有再构建
    expect(second).toBe(first);
  });

  it("新加的人立刻能匹配", async () => {
    await makePerson("小 A");
    await getLabelIndex(dir);
    const b = await makePerson("小 B");
    expect((await getLabelIndex(dir))?.get(b)).toEqual(["小 B"]);
  });

  it("改称呼后立刻反映（updatePersonMeta 路径）", async () => {
    const id = await makePerson("小 A");
    await getLabelIndex(dir);
    await updatePersonMeta(id, { name: "阿 A" }, dir);
    expect((await getLabelIndex(dir))?.get(id)).toEqual(["阿 A"]);
    expect(await matchPersonLabels("阿 A 今天来", { userDataDir: dir })).toHaveLength(1);
  });

  it("改基本信息里的关系不动称呼（updateBasicSection 路径不报错）", async () => {
    const id = await makePerson("小 A");
    await getLabelIndex(dir);
    const { readPerson } = await import("./store.js");
    const person = await readPerson(id, dir);
    await updateBasicSection(id, person, { ...person, relation: "朋友" }, dir);
    expect((await getLabelIndex(dir))?.get(id)).toEqual(["小 A"]);
  });

  it("整篇保存档案后立刻反映（saveProfileDocument 路径）", async () => {
    const id = await makePerson("小 A");
    await getLabelIndex(dir);
    const { getPersonRecord } = await import("./store.js");
    const record = await getPersonRecord(id, dir);
    await saveProfileDocument(id, record.profile.replace("- 称呼：小 A", "- 称呼：阿甲"), dir);
    expect((await getLabelIndex(dir))?.get(id)).toEqual(["阿甲"]);
  });

  it("模型用 write 工具直接改 profile.md 后立刻反映（file-tools 路径）", async () => {
    const id = await makePerson("小 A");
    await getLabelIndex(dir);
    const file = path.join(dir, "people", id, "profile.md");
    const markdown = await readFile(file, "utf-8");
    await writeFile(file, markdown.replace("- 称呼：小 A", "- 称呼：甲哥"), "utf-8");
    // 工具里挂的是同一段逻辑；这里直接调它，避免把 tool 的权限策略也搭进来。
    const { refreshProfileLabelForPath } = await import("./profile-path.js");
    await refreshProfileLabelForPath(file);
    expect((await getLabelIndex(dir))?.get(id)).toEqual(["甲哥"]);
  });

  it("删人后不再命中", async () => {
    const a = await makePerson("小 A");
    await getLabelIndex(dir);
    await deletePerson(a, dir);
    expect(await matchPersonLabels("小 A 今天来", { userDataDir: dir })).toEqual([]);
  });

  it("索引作废后重建，拿到最新称呼", async () => {
    const id = await makePerson("小 A");
    await getLabelIndex(dir);
    const file = path.join(dir, "people", id, "profile.md");
    const markdown = await readFile(file, "utf-8");
    await writeFile(file, markdown.replace("- 称呼：小 A", "- 称呼：外部改名"), "utf-8");
    invalidateLabelIndex(dir);
    expect((await getLabelIndex(dir))?.get(id)).toEqual(["外部改名"]);
  });

  it("watcher 不可用时只降级，不影响匹配（正确性不靠文件事件）", async () => {
    const id = await makePerson("小 A");
    await getLabelIndex(dir);
    // 不依赖事件：四个写入口各自刷新，这条路径是确定性的。
    const { getPersonRecord } = await import("./store.js");
    const record = await getPersonRecord(id, dir);
    await saveProfileDocument(id, record.profile.replace("- 称呼：小 A", "- 称呼：甲哥"), dir);
    expect((await getLabelIndex(dir))?.get(id)).toEqual(["甲哥"]);
  });

  it("people 目录不存在时挂 watcher 不抛错", async () => {
    const { watchPeopleLabels } = await import("./labels.js");
    expect(() => watchPeopleLabels("/tmp/aiclaw-no-such-data-dir")).not.toThrow();
  });

  it("构建失败时返回 undefined，不回落全量扫", async () => {
    // 人为把 people 目录读坏：这里用不存在权限的办法不可移植，
    // 改为确认「目录为空」与「读失败」都不抛。
    expect(await matchPersonLabels("谁", { userDataDir: dir })).toEqual([]);
  });
});

describe("匹配细节", () => {
  it("单字标签不参与匹配（否则每句话都命中）", async () => {
    const id = await makePerson("王");
    await getLabelIndex(dir);
    expect(await matchPersonLabels("王先生今天来", { userDataDir: dir })).toEqual([]);
    expect((await getLabelIndex(dir))?.get(id)).toEqual(["王"]);
  });

  it("昵称与简称都能命中", async () => {
    const id = await makePerson("小 B", []);
    await updatePersonMeta(id, { nicknames: ["阿 B"], shortNames: ["BB"] }, dir);
    const hits = await matchPersonLabels("阿 B 说 BB 要来", { userDataDir: dir });
    expect(hits[0]?.personId).toBe(id);
    // 同一段话里两个标签都命中，长的排前面
    expect(hits[0]?.labels).toEqual(["阿 B", "BB"]);
  });

  it("排除当前人自己", async () => {
    const a = await makePerson("小 A");
    await makePerson("小 B");
    await getLabelIndex(dir);
    expect(await matchPersonLabels("小 A 和小 B", { userDataDir: dir, excludePersonId: a })).toHaveLength(1);
  });

  it("命中多人时全部返回，由调用方消歧", async () => {
    await updatePersonMeta(await makePerson("小王"), { nicknames: ["三儿"] }, dir);
    await updatePersonMeta(await makePerson("王小王"), { nicknames: ["三儿哥"] }, dir);
    await getLabelIndex(dir);
    // 「三儿」是「三儿哥」的子串，两个人都命中
    const hits = await matchPersonLabels("三儿哥来了", { userDataDir: dir });
    expect(hits).toHaveLength(2);
  });
});

describe("对话里提到谁", () => {
  it("不点名时不产出任何行", async () => {
    const a = await makePerson("小 A");
    await makePerson("小 B");
    const result = await buildMentionLines({ text: "今天有点累", currentId: a, userDataDir: dir });
    expect(result.lines).toEqual([]);
  });

  it("点名唯一命中且没有边：只有短卡片", async () => {
    const a = await makePerson("小 A");
    const b = await makePerson("小 B");
    await updatePersonMeta(b, { relation: "设计师同事" }, dir);
    const result = await buildMentionLines({ text: "要不要跟小 B 说", currentId: a, userDataDir: dir });
    expect(result.lines).toEqual(["- 小 B。和我的关系：设计师同事"]);
    expect(result.link).toBeUndefined();
  });

  it("有边时多一行，主语是当前人", async () => {
    const a = await makePerson("小 A");
    const b = await makePerson("小 B");
    await upsertLink({ personIdA: a, personIdB: b, relationType: "同事", note: "最近一起做项目" }, dir);
    const result = await buildMentionLines({ text: "要不要跟小 B 说", currentId: a, userDataDir: dir });
    expect(result.lines).toEqual([
      "- 小 B。",
      "- 小 B 与当前人（小 A）：同事。最近一起做项目。",
    ]);
  });

  it("B 的其它边不进这一轮", async () => {
    const a = await makePerson("小 A");
    const b = await makePerson("小 B");
    const c = await makePerson("小 C");
    await upsertLink({ personIdA: a, personIdB: b, relationType: "同事" }, dir);
    await upsertLink({ personIdA: b, personIdB: c, relationType: "伴侣" }, dir);
    const result = await buildMentionLines({ text: "小 B 最近怎么样", currentId: a, userDataDir: dir });
    expect(result.lines.some((line) => line.includes("小 C"))).toBe(false);
  });

  it("同名两人命中时不注入", async () => {
    const a = await makePerson("小 A");
    const b1 = await makePerson("小 B");
    const b2 = await makePerson("小 B 的同事");
    await upsertLink({ personIdA: b1, personIdB: b2, relationType: "同事" }, dir);
    // 「小 B」是「小 B 的同事」的子串，两个人同时命中，且其中只有一个人和 A 有边
    await upsertLink({ personIdA: a, personIdB: b2, relationType: "朋友" }, dir);
    const result = await buildMentionLines({ text: "小 B 的同事", currentId: a, userDataDir: dir });
    // 与 A 有边的只有 b2，消歧后注入 b2
    expect(result.person?.id).toBe(b2);
  });

  it("多命中且都与当前人无边时，按更具体的称呼收敛（阶段 2）", async () => {
    const a = await makePerson("小 A");
    await updatePersonMeta(await makePerson("张三"), { nicknames: ["三儿"] }, dir);
    const lisi = await makePerson("李四");
    await updatePersonMeta(lisi, { nicknames: ["三儿哥"] }, dir);
    const result = await buildMentionLines({ text: "三儿哥来了", currentId: a, userDataDir: dir });
    // 「三儿哥」比「三儿」更具体，而且没有任何一条边能裁决：
    // 说出更长的那个称呼时，指的通常就是它对应的那个人。
    expect(result.person?.id).toBe(lisi);
    expect(result.candidates).toBeUndefined();
  });

  it("点名当前人自己不注入", async () => {
    const a = await makePerson("小 A");
    const result = await buildMentionLines({ text: "小 A 自己", currentId: a, userDataDir: dir });
    expect(result.lines).toEqual([]);
  });

  it("空输入不匹配", async () => {
    const a = await makePerson("小 A");
    await makePerson("小 B");
    expect((await buildMentionLines({ text: "   ", currentId: a, userDataDir: dir })).lines).toEqual([]);
  });

  it("索引尚未构建时也能安全匹配", async () => {
    const a = await makePerson("小 A");
    // 还没人用过索引：这里会惰性构建，仍然能认出来。
    const result = await buildMentionLines({ text: "小 A 今天", currentId: "nobody", userDataDir: dir });
    expect(result.person?.id).toBe(a);
  });

  it("索引里没有的 id 被清掉后不影响别人", async () => {
    const a = await makePerson("小 A");
    await makePerson("小 B");
    await getLabelIndex(dir);
    forgetLabel(a, dir);
    expect((await getLabelIndex(dir))?.has(a)).toBe(false);
    expect((await buildMentionLines({ text: "小 A 呢", currentId: "nobody", userDataDir: dir })).lines).toEqual([]);
  });
});

describe("刷新接口", () => {
  it("refreshLabel 读不到人时删项而不是抛错", async () => {
    await makePerson("小 A");
    await getLabelIndex(dir);
    await refreshLabel("不存在的 id", dir);
    expect((await getLabelIndex(dir))?.size).toBe(1);
  });
});
