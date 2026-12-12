import { describe, expect, it } from "vitest";
import { extraToolsForSession, requiresToolPermission } from "./chat-handler.js";
import { DEFAULT_CONFIG } from "../config/schema.js";

describe("requiresToolPermission", () => {
  it("reads the current connection permission state for each tool call", () => {
    const client = { writePermOpen: false };

    expect(requiresToolPermission(client, "write")).toBe(true);
    expect(requiresToolPermission(client, "read")).toBe(false);

    client.writePermOpen = true;
    expect(requiresToolPermission(client, "write")).toBe(false);
  });
});

/**
 * 「发送」和「重新生成」必须注册同一套按轮工具。
 *
 * 踩过的坑：重新生成只给全局会话挂了 `get_people_overview`，人物会话重生成时
 * 连 `get_person_summary` 都没有——模型想回头再查一次提到的人会直接失败，
 * 而且两条路径的差异没有任何报错，只有实际用起来才看得出来。
 */
describe("extraToolsForSession", () => {
  it("人物会话给 get_person_summary", () => {
    expect(extraToolsForSession("abc123", DEFAULT_CONFIG).map((tool) => tool.name))
      .toEqual(["get_person_summary"]);
  });

  it("全局会话给 get_people_overview", () => {
    expect(extraToolsForSession(undefined, DEFAULT_CONFIG).map((tool) => tool.name))
      .toEqual(["get_people_overview"]);
  });

  it("两种会话都拿到且只拿到一个工具", () => {
    for (const personId of ["abc123", undefined]) {
      expect(extraToolsForSession(personId, DEFAULT_CONFIG)).toHaveLength(1);
    }
  });
});
