/**
 * 多租户升级补建：既要把新目录补上，也要把新模板文件补上。
 *
 * 这两个坑都真实发生过：
 * - 只补目录 → 老租户索引监听报 WARN、心得页空白；
 * - 只补目录 → 新增的 `knowledge_base/情感/` 永远不出现。
 */

import { describe, it, expect, beforeEach, afterEach } from "vitest";
import { mkdir, readFile, rm, writeFile, access } from "node:fs/promises";
import path from "node:path";
import { bootstrapTenant } from "./background.js";
import { initConfig } from "../config/index.js";
import { setupTestDir, cleanupTestDir } from "../test-utils.js";

let testDir: string;

describe("bootstrapTenant", () => {
  beforeEach(async () => {
    testDir = await setupTestDir("background-test");
  });

  afterEach(async () => {
    await cleanupTestDir(testDir);
  });

  it("给已存在的租户补上后来新增的模板文件", async () => {
    // 模拟「老版本建号」的租户：情感领域在它初始化时还不存在，
    // 所以既没有文件，`.installed_templates.json` 里也没有安装记录。
    await initConfig(testDir);
    await rm(path.join(testDir, "knowledge_base", "情感"), { recursive: true, force: true });
    const installedFile = path.join(testDir, ".installed_templates.json");
    const installed = JSON.parse(await readFile(installedFile, "utf-8")) as string[];
    await writeFile(
      installedFile,
      JSON.stringify(installed.filter((relPath) => !relPath.startsWith("knowledge_base/情感/")), null, 2),
      "utf-8",
    );

    await bootstrapTenant(testDir);

    const rulesPath = path.join(testDir, "knowledge_base", "情感", "rules.md");
    await expect(readFile(rulesPath, "utf-8")).resolves.toContain("## 身份");
  });

  it("不恢复用户主动删掉的模板文件（trackInstalled）", async () => {
    await initConfig(testDir);
    const rulesPath = path.join(testDir, "knowledge_base", "情感", "rules.md");
    await rm(rulesPath);

    await bootstrapTenant(testDir);

    // 装过一次就记下来了：用户删掉是明确意图，下次扫描不该又冒出来。
    await expect(access(rulesPath)).rejects.toThrow();
  });

  it("不覆盖租户改过的模板内容", async () => {
    await initConfig(testDir);
    const rulesPath = path.join(testDir, "knowledge_base", "情感", "rules.md");
    await writeFile(rulesPath, "## 身份\n我自己的立场。\n", "utf-8");

    await bootstrapTenant(testDir);

    await expect(readFile(rulesPath, "utf-8")).resolves.toBe("## 身份\n我自己的立场。\n");
  });

  it("补建老租户缺失的目录", async () => {
    await initConfig(testDir);
    const peopleDir = path.join(testDir, "people");
    await rm(peopleDir, { recursive: true, force: true });

    await bootstrapTenant(testDir);

    await expect(access(peopleDir)).resolves.toBeUndefined();
  });

  /**
   * 没有 config.json 说明这不是租户，而是别处的一份普通数据目录
   * （测试目录、安装根旧布局）。往那里铺模板会凭空造出 config.json 和
   * 示例知识库，改变 `/api/knowledge` 的结果。
   */
  it("不往未初始化的目录铺模板", async () => {
    await mkdir(path.join(testDir, "knowledge_base"), { recursive: true });

    await bootstrapTenant(testDir);

    await expect(access(path.join(testDir, "config.json"))).rejects.toThrow();
    await expect(access(path.join(testDir, "knowledge_base", "示例"))).rejects.toThrow();
  });
});
