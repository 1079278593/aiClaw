import { describe, expect, it, beforeEach, afterEach } from "vitest";
import fs from "node:fs/promises";
import os from "node:os";
import path from "node:path";
import { createSession, loadSession, renameSession } from "./index.js";
import {
  autoTitleSession,
  cleanTitle,
  isPlaceholderTitle,
  setTitleCompleter,
  buildTitleMaterials,
  countRounds,
} from "./auto-title.js";
import type { Config } from "../config/index.js";

const fakeConfig = {
  compaction: { provider: "zai", model: "glm-4.5-air", thinkingEffort: "off" },
} as unknown as Config;

const silentLogger = { info: () => undefined, warn: () => undefined };

let dir: string;

beforeEach(async () => {
  dir = await fs.mkdtemp(path.join(os.tmpdir(), "auto-title-"));
  setTitleCompleter(undefined);
});

afterEach(async () => {
  setTitleCompleter(undefined);
  await fs.rm(dir, { recursive: true, force: true });
});

async function seedRound(sessionId: string, rounds = 1): Promise<void> {
  const session = await loadSession(sessionId, dir);
  for (let index = 0; index < rounds; index += 1) {
    session.messages.push({
      id: `u${index}`,
      role: "user",
      content: `第 ${index} 个问题：他借了钱不还怎么办`,
      timestamp: new Date().toISOString(),
    });
    session.messages.push({
      id: `a${index}`,
      role: "assistant",
      content: "可以先把聊天记录和转账凭证整理出来。",
      timestamp: new Date().toISOString(),
    });
  }
  const { saveSession } = await import("./index.js");
  await saveSession(session, dir);
}

describe("cleanTitle", () => {
  it("去掉引号、书名号与「标题：」前缀", () => {
    expect(cleanTitle("「借钱不还的应对」")).toBe("借钱不还的应对");
    expect(cleanTitle('标题：借钱不还的应对')).toBe("借钱不还的应对");
    expect(cleanTitle("`催款话术`")).toBe("催款话术");
  });

  it("只取第一行，并去掉结尾标点", () => {
    expect(cleanTitle("催款话术。\n解释：巴拉巴拉")).toBe("催款话术");
  });

  it("超长截断到 20 字", () => {
    const long = "一".repeat(50);
    expect(cleanTitle(long)).toHaveLength(20);
  });

  it("空输入得到空串", () => {
    expect(cleanTitle("   ")).toBe("");
  });
});

describe("isPlaceholderTitle", () => {
  it("占位名与空串都算占位", () => {
    expect(isPlaceholderTitle("新对话")).toBe(true);
    expect(isPlaceholderTitle("New Chat")).toBe(true);
    expect(isPlaceholderTitle("")).toBe(true);
    expect(isPlaceholderTitle(undefined)).toBe(true);
  });

  it("用户改过的名字不算占位", () => {
    expect(isPlaceholderTitle("借钱不还")).toBe(false);
  });
});

describe("countRounds", () => {
  it("只数 assistant，工具结果不算一轮", () => {
    expect(countRounds({
      messages: [
        { role: "user" },
        { role: "tool" },
        { role: "assistant" },
      ],
    })).toBe(1);
  });
});

describe("buildTitleMaterials", () => {
  it("带上一问一答，并对超长内容截断", () => {
    const text = buildTitleMaterials("问".repeat(1000), "答");
    expect(text).toContain("用户：");
    expect(text).toContain("助手：");
    expect(text).not.toContain("问".repeat(700));
  });
});

describe("autoTitleSession", () => {
  it("第一轮后把「新对话」改成模型给的名字", async () => {
    const session = await createSession(undefined, dir, "p1");
    await seedRound(session.id);
    setTitleCompleter(async () => "  「借钱不还怎么办」  ");

    const title = await autoTitleSession({
      sessionId: session.id,
      userText: "他借了钱不还怎么办",
      assistantText: "先整理凭证",
      config: fakeConfig,
      logger: silentLogger,
      userDataDir: dir,
    });

    expect(title).toBe("借钱不还怎么办");
    expect((await loadSession(session.id, dir)).title).toBe("借钱不还怎么办");
  });

  it("用户自己改过名的会话不动", async () => {
    const session = await createSession(undefined, dir, "p1");
    await seedRound(session.id);
    await renameSession(session.id, "我自己起的名字", dir);
    let called = false;
    setTitleCompleter(async () => {
      called = true;
      return "别的名字";
    });

    const title = await autoTitleSession({
      sessionId: session.id,
      userText: "问题",
      assistantText: "回答",
      config: fakeConfig,
      logger: silentLogger,
      userDataDir: dir,
    });

    expect(title).toBeNull();
    expect(called).toBe(false);
    expect((await loadSession(session.id, dir)).title).toBe("我自己起的名字");
  });

  it("已经聊过两轮的会话不再用单轮内容起名", async () => {
    const session = await createSession(undefined, dir, "p1");
    await seedRound(session.id, 2);
    let called = false;
    setTitleCompleter(async () => {
      called = true;
      return "不该出现";
    });

    const title = await autoTitleSession({
      sessionId: session.id,
      userText: "问题",
      assistantText: "回答",
      config: fakeConfig,
      logger: silentLogger,
      userDataDir: dir,
    });

    expect(title).toBeNull();
    expect(called).toBe(false);
  });

  it("模型失败时静默，标题保持占位名", async () => {
    const session = await createSession(undefined, dir, "p1");
    await seedRound(session.id);
    setTitleCompleter(async () => {
      throw new Error("模型挂了");
    });

    const title = await autoTitleSession({
      sessionId: session.id,
      userText: "问题",
      assistantText: "回答",
      config: fakeConfig,
      logger: silentLogger,
      userDataDir: dir,
    });

    expect(title).toBeNull();
    expect((await loadSession(session.id, dir)).title).toBe("新对话");
  });

  it("模型返回空标题时不写回", async () => {
    const session = await createSession(undefined, dir, "p1");
    await seedRound(session.id);
    setTitleCompleter(async () => "   ");

    const title = await autoTitleSession({
      sessionId: session.id,
      userText: "问题",
      assistantText: "回答",
      config: fakeConfig,
      logger: silentLogger,
      userDataDir: dir,
    });

    expect(title).toBeNull();
    expect((await loadSession(session.id, dir)).title).toBe("新对话");
  });

  it("没有用户原文或没有回复时不动", async () => {
    const session = await createSession(undefined, dir, "p1");
    await seedRound(session.id);
    let called = false;
    setTitleCompleter(async () => {
      called = true;
      return "x";
    });

    expect(await autoTitleSession({
      sessionId: session.id,
      userText: "   ",
      assistantText: "回答",
      config: fakeConfig,
      logger: silentLogger,
      userDataDir: dir,
    })).toBeNull();
    expect(await autoTitleSession({
      sessionId: session.id,
      userText: "问题",
      assistantText: "  ",
      config: fakeConfig,
      logger: silentLogger,
      userDataDir: dir,
    })).toBeNull();
    expect(called).toBe(false);
  });
});
