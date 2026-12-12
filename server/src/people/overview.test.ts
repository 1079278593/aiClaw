import { mkdtemp, rm } from "node:fs/promises";
import { tmpdir } from "node:os";
import path from "node:path";
import { afterEach, beforeEach, describe, expect, it } from "vitest";
import { DEFAULT_FS_POLICY } from "../config/schema.js";
import { ensureDirectories, getPaths } from "../config/paths.js";
import { appendEntry, createPerson, replaceCurrent } from "./store.js";
import { createGetPeopleOverviewTool } from "./overview.js";

describe("get_people_overview", () => {
  let dir: string;

  beforeEach(async () => {
    dir = await mkdtemp(path.join(tmpdir(), "aiclaw-people-overview-"));
    process.env.AICLAW_DATA_DIR = dir;
    await ensureDirectories(getPaths(dir));
  });

  afterEach(async () => {
    await rm(dir, { recursive: true, force: true });
  });

  it("returns recent evidence with timestamps and speaker labels", async () => {
    const { person } = await createPerson("甲", dir);
    await appendEntry(person.id, { kind: "line", speaker: "them", text: "周日可以，但要早回。" }, dir);
    await appendEntry(person.id, { kind: "line", speaker: "me", text: "九点出发可以吗？" }, dir);

    const result = await createGetPeopleOverviewTool(DEFAULT_FS_POLICY).execute({});

    expect(result.isError).toBeFalsy();
    expect(result.content).toContain("称呼：甲");
    expect(result.content).toContain("对方：周日可以，但要早回。");
    expect(result.content).toContain("我：九点出发可以吗？");
    expect(result.content).toMatch(/\[20\d\d-/);
    expect(result.content).not.toContain("schemaVersion");
  });

  it("待回复查询保留自述来源，忽略旧建议和受限记录", async () => {
    const { person } = await createPerson("甲", dir);
    await appendEntry(person.id, { kind: "note", text: "我想问她几点见" + "。".repeat(400) + "草稿还没发。" }, dir);
    await replaceCurrent(person.id, "应该立即回复。", dir);
    const result = await createGetPeopleOverviewTool(DEFAULT_FS_POLICY).execute({ repliesOnly: true });
    expect(result.content).toContain("用户自述（可能含草稿或转述）：我想问她几点见");
    expect(result.content).toContain("〔中段省略〕");
    expect(result.content).toContain("草稿还没发");
    expect(result.content).not.toContain("应该立即回复");
    const restricted = { ...DEFAULT_FS_POLICY, denied: [`people/${person.id}/entries.jsonl`] };
    expect((await createGetPeopleOverviewTool(restricted).execute({})).content).not.toContain("草稿还没发");
  });
});
