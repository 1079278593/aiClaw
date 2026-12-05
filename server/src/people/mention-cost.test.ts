/**
 * 一轮对话的读盘成本。
 *
 * 计划里的硬要求：第二轮及以后的人物对话**不** `readdir(people)`、
 * **不**逐人 `readPerson`。这是当初决定用内存索引的全部理由，
 * 只能靠计数器断言，行为本身看不出差别。
 */

import { describe, expect, it, beforeEach, vi } from "vitest";

const counters = { readdir: 0, readPerson: 0 };

vi.mock("./store.js", async (importOriginal) => {
  const actual = await importOriginal<typeof import("./store.js")>();
  return {
    ...actual,
    readPerson: async (...args: Parameters<typeof actual.readPerson>) => {
      counters.readPerson += 1;
      return actual.readPerson(...args);
    },
    listPeople: async (...args: Parameters<typeof actual.listPeople>) => {
      counters.readdir += 1;
      return actual.listPeople(...args);
    },
  };
});

vi.mock("node:fs/promises", async (importOriginal) => {
  const actual = await importOriginal<typeof import("node:fs/promises")>();
  return {
    ...actual,
    readdir: async (...args: Parameters<typeof actual.readdir>) => {
      counters.readdir += 1;
      return actual.readdir(...args);
    },
  };
});

const { buildMentionLines } = await import("./mention.js");
const { resetLabelIndexes } = await import("./labels.js");
const { createPerson, updatePersonMeta } = await import("./store.js");
const { upsertLink } = await import("./links.js");
const { setupTestDir } = await import("../test-utils.js");

let dir = "";

beforeEach(async () => {
  dir = await setupTestDir("people-mention-cost");
  resetLabelIndexes();
  counters.readdir = 0;
  counters.readPerson = 0;
});

describe("一轮对话的读盘成本", () => {
  it("冷启动付一次账，之后每轮都不再扫目录或逐人读档案", async () => {
    const a = (await createPerson("小 A", dir)).person.id;
    const b = (await createPerson("小 B", dir)).person.id;
    await updatePersonMeta(b, { nicknames: ["阿 B"] }, dir);
    await upsertLink({ personIdA: a, personIdB: b, relationType: "同事" }, dir);
    resetLabelIndexes();

    // 第一轮：构建索引，读目录一次 + 每人一次。
    counters.readdir = 0;
    counters.readPerson = 0;
    await buildMentionLines({ text: "跟小 B 说一声", currentId: a, userDataDir: dir });
    expect(counters.readdir).toBe(1);
    // 索引里每个人读一次（a、b），加上拼卡片时读 B 与当前人 A。
    expect(counters.readPerson).toBeGreaterThan(0);

    // 第二轮起：零扫目录。命中的那一个人仍要读一次（卡片要名字和关系），
    // 但不再是「人数」量级。
    counters.readdir = 0;
    counters.readPerson = 0;
    await buildMentionLines({ text: "跟小 B 说一声", currentId: a, userDataDir: dir });
    expect(counters.readdir).toBe(0);
    expect(counters.readPerson).toBeLessThanOrEqual(2);

    // 第三轮：完全相同的输入，仍然零扫目录。
    counters.readdir = 0;
    counters.readPerson = 0;
    await buildMentionLines({ text: "阿 B 那边怎么回", currentId: a, userDataDir: dir });
    expect(counters.readdir).toBe(0);
  });

  it("没点名时一轮不读任何档案", async () => {
    const a = (await createPerson("小 A", dir)).person.id;
    await createPerson("小 B", dir);
    await buildMentionLines({ text: "预热", currentId: a, userDataDir: dir });

    counters.readdir = 0;
    counters.readPerson = 0;
    const result = await buildMentionLines({ text: "今天有点累", currentId: a, userDataDir: dir });
    expect(result.lines).toEqual([]);
    expect(counters.readdir).toBe(0);
    expect(counters.readPerson).toBe(0);
  });
});
