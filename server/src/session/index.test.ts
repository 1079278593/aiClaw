/**
 * Session module tests
 */

import { describe, it, expect, beforeEach, afterEach } from "vitest";
import { randomBytes } from "node:crypto";
import { rm } from "node:fs/promises";
import path from "node:path";
import {
  generateId,
  createSession,
  loadSession,
  saveSession,
  deleteSession,
  addMessage,
  listSessions,
  listPersonSessions,
  getInitialSession,
  renameSession,
  prepareRegenerate,
  repairToolCallPairing,
} from "./index.js";
import { setLastActiveSession } from "../app-state/index.js";

const testDir = path.join(process.cwd(), ".test-data", `session-test-${randomBytes(8).toString("hex")}`);

describe("session", () => {
  beforeEach(async () => {
    await rm(testDir, { recursive: true, force: true });
  });

  afterEach(async () => {
    await rm(testDir, { recursive: true, force: true });
  });

  it("generateId returns unique 32-char hex ids", () => {
    const a = generateId();
    const b = generateId();
    expect(a).toHaveLength(32);
    expect(b).toHaveLength(32);
    expect(a).not.toBe(b);
  });

  it("createSession persists and loadSession restores metadata", async () => {
    const session = await createSession("Test Session", testDir);
    session.lastProvider = "dashscope";
    session.lastModel = "qwen3.6-plus";
    await saveSession(session, testDir);

    const loaded = await loadSession(session.id, testDir);
    expect(loaded.title).toBe("Test Session");
    expect(loaded.lastProvider).toBe("dashscope");
    expect(loaded.lastModel).toBe("qwen3.6-plus");
  });

  it("createSession auto-generates unique titles when title is omitted", async () => {
    const first = await createSession(undefined, testDir);
    const second = await createSession(undefined, testDir);

    expect(first.title).toBe("New Chat");
    expect(second.title).toBe("New Chat 2");
  });

  it("addMessage appends to session and updates timestamp", async () => {
    const session = await createSession("Test", testDir);
    const originalUpdatedAt = session.updatedAt;
    await new Promise((resolve) => setTimeout(resolve, 10));

    const updated = await addMessage(session.id, {
      id: "m1",
      role: "user",
      content: "Hello",
      timestamp: new Date().toISOString(),
    }, testDir);

    expect(updated.messages).toHaveLength(1);
    expect(updated.updatedAt).not.toBe(originalUpdatedAt);
  });

  it("listSessions sorts by updatedAt descending", async () => {
    const first = await createSession("First", testDir);
    await new Promise((resolve) => setTimeout(resolve, 10));
    const second = await createSession("Second", testDir);

    const sessions = await listSessions(testDir);
    expect(sessions[0].id).toBe(second.id);
    expect(sessions[1].id).toBe(first.id);
  });

  it("deleteSession removes session file", async () => {
    const session = await createSession("Delete Me", testDir);
    await deleteSession(session.id, testDir);
    await expect(loadSession(session.id, testDir)).rejects.toThrow();
  });

  it("renameSession updates persisted title", async () => {
    const session = await createSession("Before Rename", testDir);
    await renameSession(session.id, "After Rename", testDir);

    const loaded = await loadSession(session.id, testDir);
    expect(loaded.title).toBe("After Rename");
  });

  it("renameSession rejects blank titles", async () => {
    const session = await createSession("Keep Me", testDir);
    await expect(renameSession(session.id, "   ", testDir)).rejects.toThrow("Session title is required");
  });

  it("prepareRegenerate 截到这条回答之前，并把那条提问交回去", async () => {
    const session = await createSession("Regen", testDir);
    await addMessage(session.id, { id: "u1", role: "user", content: "第一问", timestamp: new Date().toISOString() }, testDir);
    await addMessage(session.id, { id: "a1", role: "assistant", content: "第一答", timestamp: new Date().toISOString() }, testDir);
    await addMessage(session.id, { id: "u2", role: "user", content: "第二问", timestamp: new Date().toISOString() }, testDir);
    await addMessage(session.id, { id: "a2", role: "assistant", content: "第二答", timestamp: new Date().toISOString() }, testDir);

    const prepared = await prepareRegenerate(session.id, "a2", testDir);
    expect(prepared).not.toBeNull();
    // 交回的是「这条回答之前的那条提问」，不是最早那条。
    expect(prepared!.prompt.id).toBe("u2");

    // 落盘结果：a2 及其之后都没了，u2 留着（重跑时要拿它再问一次）。
    const loaded = await loadSession(session.id, testDir);
    expect(loaded.messages.map((message) => message.id)).toEqual(["u1", "a1", "u2"]);
  });

  it("prepareRegenerate 对不存在的 id 返回 null，不静默清空会话", async () => {
    const session = await createSession("Regen missing", testDir);
    await addMessage(session.id, { id: "u1", role: "user", content: "问", timestamp: new Date().toISOString() }, testDir);
    await addMessage(session.id, { id: "a1", role: "assistant", content: "答", timestamp: new Date().toISOString() }, testDir);

    expect(await prepareRegenerate(session.id, "nope", testDir)).toBeNull();
    // 用户消息本身不能被当成重做目标。
    expect(await prepareRegenerate(session.id, "u1", testDir)).toBeNull();

    const loaded = await loadSession(session.id, testDir);
    expect(loaded.messages).toHaveLength(2);
  });

  it("getInitialSession restores last active session when valid", async () => {
    const older = await createSession("Older", testDir);
    await new Promise((resolve) => setTimeout(resolve, 10));
    const newer = await createSession("Newer", testDir);
    await setLastActiveSession(older.id, testDir);

    const initial = await getInitialSession(testDir);
    expect(initial.id).toBe(older.id);
    expect(initial.id).not.toBe(newer.id);
  });

  it("getInitialSession falls back to newest session when app state missing", async () => {
    const first = await createSession("First", testDir);
    await new Promise((resolve) => setTimeout(resolve, 10));
    const second = await createSession("Second", testDir);

    const initial = await getInitialSession(testDir);
    expect(initial.id).toBe(second.id);
    expect(initial.id).not.toBe(first.id);
  });

  it("getInitialSession creates New Chat when no sessions exist", async () => {
    const initial = await getInitialSession(testDir);
    expect(initial.title).toBe("New Chat");
    expect(initial.messages).toEqual([]);
  });

  it("persists personId and does not pick that session as the default chat", async () => {
    const chat = await createSession("Chat", testDir);
    const analysis = await createSession(undefined, testDir, "personA");
    expect(analysis.title).toBe("新对话");
    expect(analysis.personId).toBe("personA");

    await addMessage(analysis.id, {
      id: "m1",
      role: "user",
      content: "怎么回",
      timestamp: new Date().toISOString(),
    }, testDir);
    const loaded = await loadSession(analysis.id, testDir);
    expect(loaded.personId).toBe("personA");
    expect(loaded.messages).toHaveLength(1);

    const scoped = await listPersonSessions("personA", testDir);
    expect(scoped.map((session) => session.id)).toEqual([analysis.id]);
    expect((await getInitialSession(testDir)).id).toBe(chat.id);

    await deleteSession(analysis.id, testDir);
    expect(await listPersonSessions("personA", testDir)).toEqual([]);
  });

  it("creates a normal chat when the only existing session belongs to a person", async () => {
    await createSession(undefined, testDir, "personB");
    const initial = await getInitialSession(testDir);
    expect(initial.personId).toBeUndefined();
    expect(initial.title).toBe("New Chat");
  });

  describe("repairToolCallPairing", () => {
    const assistantWithCalls = (ids: string[]) => ({
      id: "a1",
      role: "assistant" as const,
      content: "让我看一下",
      timestamp: "2026-01-01T00:00:00.000Z",
      tool_calls: ids.map((id) => ({
        id,
        type: "function" as const,
        function: { name: "read_file", arguments: "{}" },
      })),
    });
    const toolResult = (id: string) => ({
      id: "t1",
      role: "tool" as const,
      content: "内容",
      timestamp: "2026-01-01T00:00:01.000Z",
      tool_call_id: id,
    });

    it("给缺失的 tool_call 补一条占位结果", () => {
      const messages: any[] = [assistantWithCalls(["c1", "c2"]), toolResult("c1")];
      repairToolCallPairing(messages);
      const toolIds = messages.filter((m) => m.role === "tool").map((m) => m.tool_call_id);
      expect(toolIds).toEqual(["c1", "c2"]);
      // 补的那条要落在 assistant 后面，不能跑到其它消息之后。
      expect(messages[1].tool_call_id).toBe("c1");
      expect(messages[2].tool_call_id).toBe("c2");
    });

    it("夹在用户消息后面的 tool 会被挪回它的 tool_calls 后面，孤立的 tool 丢掉", () => {
      const messages: any[] = [
        assistantWithCalls(["c1"]),
        { id: "u", role: "user", content: "下一句", timestamp: "2026-01-01T00:00:02.000Z" },
        toolResult("c1"),
        { id: "orphan", role: "tool", content: "没人要", timestamp: "2026-01-01T00:00:03.000Z", tool_call_id: "missing" },
      ];
      repairToolCallPairing(messages);
      expect(messages.map((m) => m.role)).toEqual(["assistant", "tool", "user"]);
      expect(messages[1].tool_call_id).toBe("c1");
    });

    it("配对完整时不动任何消息", () => {
      const messages: any[] = [assistantWithCalls(["c1"]), toolResult("c1")];
      const before = JSON.stringify(messages);
      repairToolCallPairing(messages);
      expect(JSON.stringify(messages)).toBe(before);
    });

    it("历史里坏掉的 tool_calls 读出来就已补齐，不会让会话一直发不出去", async () => {
      const session = await createSession("坏历史", testDir);
      await addMessage(session.id, {
        id: "u1",
        role: "user",
        content: "读一下",
        timestamp: new Date().toISOString(),
      }, testDir);
      await addMessage(session.id, {
        id: "a1",
        role: "assistant",
        content: "好的",
        timestamp: new Date().toISOString(),
        tool_calls: [
          { id: "c9", type: "function", function: { name: "read_file", arguments: "{}" } },
        ],
      }, testDir);

      const loaded = await loadSession(session.id, testDir);
      // 关键：读出来的历史里，那个 tool_call 已经有结果了。
      // 否则下一次请求会被服务商 4xx，整个会话再也发不出去。
      const tool = loaded.messages.find((m) => m.role === "tool");
      expect(tool?.tool_call_id).toBe("c9");
    });
  });
});
