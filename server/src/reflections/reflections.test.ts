import { access, mkdtemp, mkdir, readFile, readdir, rename, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import path from "node:path";
import sharp from "sharp";
import { afterEach, describe, expect, it } from "vitest";
import { BRAND_SLUG } from "../brand.js";
import { parseDistillDoc, parseSources, renderDistillDoc } from "../distill/format.js";
import { writeDistill } from "../distill/store.js";
import {
  assetsDirRelative,
  deleteReflectionMedia,
  formatAudioMarker,
  listOrphanAssets,
  relativeMediaSrc,
  rewriteAssetsPrefixInBody,
  writeReflectionMedia,
} from "./media.js";
import { parseOccurredLine, parseReflectionPaste } from "./parse.js";
import {
  createReflection,
  deleteReflection,
  deleteReflectionFolder,
  importReflections,
  listReflectionTree,
  listReflections,
  mkdirReflection,
  moveReflection,
  organizeReflectionByDate,
  readReflection,
  renameReflectionFolder,
  resolveReflectionPath,
  updateReflection,
} from "./store.js";

describe("parseReflectionPaste", () => {
  it("parses title, chinese datetime+context, and body", () => {
    const items = parseReflectionPaste(
      ["想法的 时刻 独占性", "2026年10月28日11:28:28 于大沙河散步时，姆巴佩事件", "", "xxx正文xxx"].join("\n"),
    );
    expect(items).toHaveLength(1);
    expect(items[0].title).toBe("想法的 时刻 独占性");
    expect(items[0].occurredAt).toBe("2026-10-28T11:28:28+08:00");
    expect(items[0].context).toBe("于大沙河散步时，姆巴佩事件");
    expect(items[0].body).toContain("xxx正文xxx");
  });

  it("splits multiple notes by blank lines", () => {
    const items = parseReflectionPaste(
      ["一", "2026年1月1日10:00:00 A地", "正文1", "", "二", "2026年1月2日10:00:00 B地", "正文2"].join("\n"),
    );
    expect(items.map((item) => item.title)).toEqual(["一", "二"]);
  });
});

describe("parseOccurredLine", () => {
  it("keeps non-datetime remainder as context", () => {
    expect(parseOccurredLine("2026年10月28日11:28:28 于大沙河散步时").context).toBe("于大沙河散步时");
  });
});

describe("reflections store", () => {
  let testDir = "";

  afterEach(async () => {
    if (!testDir) return;
    const { rm } = await import("node:fs/promises");
    await rm(testDir, { recursive: true, force: true });
    testDir = "";
  });

  async function setup() {
    testDir = await mkdtemp(path.join(tmpdir(), `${BRAND_SLUG}-reflections-`));
    await mkdir(testDir, { recursive: true });
    return testDir;
  }

  it("creates into inbox, lists by occurredAt, updates and deletes", async () => {
    const dir = await setup();
    const created = await createReflection({
      title: "想法的 时刻 独占性",
      occurredAt: "2026-10-28T11:28:28+08:00",
      context: "于大沙河散步时，姆巴佩事件",
      body: "xxx正文xxx",
      userDataDir: dir,
    });
    expect(created.path).toBe("reflections/inbox/想法的 时刻 独占性.md");
    expect(created.folder).toBe("inbox");

    const listed = await listReflections({ userDataDir: dir });
    expect(listed).toHaveLength(1);
    expect(listed[0].title).toBe("想法的 时刻 独占性");

    const updated = await updateReflection({
      path: created.path,
      body: "改过的正文",
      userDataDir: dir,
    });
    expect(updated.body).toContain("改过的正文");

    await deleteReflection(created.path, dir);
    expect(await listReflections({ userDataDir: dir })).toHaveLength(0);
  });

  it("lists dragged files without front matter", async () => {
    const dir = await setup();
    const folder = path.join(dir, "reflections", "从记事本");
    await mkdir(folder, { recursive: true });
    await writeFile(path.join(folder, "旧笔记.txt"), "只有正文\n第二行", "utf-8");
    const listed = await listReflections({ userDataDir: dir });
    expect(listed).toHaveLength(1);
    expect(listed[0].title).toBe("旧笔记");
    expect(listed[0].path).toBe("reflections/从记事本/旧笔记.txt");
    const doc = await readReflection(listed[0].path, dir);
    expect(doc.body).toContain("只有正文");
  });

  it("rejects path escape", () => {
    expect(() => resolveReflectionPath("../config.json", "/tmp/x")).toThrow(/路径不允许/);
  });

  it("converts txt to md on first save", async () => {
    const dir = await setup();
    const folder = path.join(dir, "reflections", "inbox");
    await mkdir(folder, { recursive: true });
    await writeFile(path.join(folder, "草稿.txt"), "正文", "utf-8");
    const updated = await updateReflection({
      path: "reflections/inbox/草稿.txt",
      title: "草稿",
      body: "新正文",
      userDataDir: dir,
    });
    expect(updated.path).toBe("reflections/inbox/草稿.md");
    expect(updated.body).toContain("新正文");
  });

  it("moves, organizes by date, imports batch, and builds tree", async () => {
    const dir = await setup();
    await mkdirReflection("主题A", dir);
    const created = await createReflection({
      title: "散步",
      occurredAt: "2026-10-28T11:28:28+08:00",
      context: "大沙河",
      body: "正文",
      folder: "inbox",
      userDataDir: dir,
    });
    const moved = await moveReflection({ from: created.path, toFolder: "主题A", userDataDir: dir });
    expect(moved.path).toBe("reflections/主题A/散步.md");

    const organized = await organizeReflectionByDate(moved.path, dir);
    expect(organized.path).toBe("reflections/2026/10/散步.md");

    const batch = await importReflections({
      text: ["甲", "2026年1月1日08:00:00 公园", "文1", "", "乙", "2026年1月2日09:00:00 家", "文2"].join("\n"),
      folder: "inbox",
      userDataDir: dir,
    });
    expect(batch.reflections).toHaveLength(2);

    const tree = await listReflectionTree(dir);
    const names = tree.map((node) => node.name);
    expect(names).toContain("2026");
    expect(names).toContain("inbox");
  });

  it("keeps createdAt when the note is edited and when its folder is renamed", async () => {
    const dir = await setup();
    const created = await createReflection({
      title: "甲",
      body: "原文",
      folder: "inbox",
      userDataDir: dir,
    });
    await new Promise((resolve) => setTimeout(resolve, 5));
    const updated = await updateReflection({
      path: created.path,
      title: "甲",
      body: "新正文",
      userDataDir: dir,
    });
    expect(updated.path).toBe(created.path);
    expect(updated.createdAt).toBe(created.createdAt);
    expect(updated.updatedAt! > created.updatedAt!).toBe(true);

    const folder = path.join(dir, "reflections", "inbox");
    const renamed = path.join(dir, "reflections", "改名");
    await rename(folder, renamed);
    const doc = await readReflection("reflections/改名/甲.md", dir);
    expect(doc.createdAt).toBe(created.createdAt);
    expect(doc.updatedAt).toBe(updated.updatedAt);
  });

  it("renames md and assets when title changes, and detects orphan assets", async () => {
    const dir = await setup();
    const created = await createReflection({
      title: "旧名",
      body: "正文",
      folder: "inbox",
      userDataDir: dir,
    });
    const written = await writeReflectionMedia({
      path: created.path,
      data: Buffer.from("x"),
      filename: "a.m4a",
      kind: "audio",
      userDataDir: dir,
    });
    const withBody = await updateReflection({
      path: created.path,
      body: `见\n\n${written.marker}`,
      userDataDir: dir,
    });
    const renamed = await updateReflection({
      path: withBody.path,
      title: "新名",
      userDataDir: dir,
    });
    expect(renamed.path).toBe("reflections/inbox/新名.md");
    expect(renamed.body).toContain("./新名.assets/");
    await access(path.join(dir, "reflections", "inbox", "新名.assets", path.basename(written.mediaPath)));

    await mkdir(path.join(dir, "reflections", "inbox", "孤儿.assets"), { recursive: true });
    await writeFile(path.join(dir, "reflections", "inbox", "孤儿.assets", "x.jpg"), "y");
    const orphans = await listOrphanAssets(dir);
    expect(orphans.some((item) => item.path.endsWith("孤儿.assets"))).toBe(true);
    expect(orphans.some((item) => item.path.endsWith("新名.assets"))).toBe(false);
  });

  it("writes sidecar media, moves and deletes with the note", async () => {
    const dir = await setup();
    const created = await createReflection({
      title: "散步随想",
      body: "前一段",
      folder: "inbox",
      userDataDir: dir,
    });
    expect(assetsDirRelative(created.path)).toBe("reflections/inbox/散步随想.assets");
    expect(relativeMediaSrc(created.path, "a.m4a")).toBe("./散步随想.assets/a.m4a");

    const written = await writeReflectionMedia({
      path: created.path,
      data: Buffer.from("fake-audio"),
      filename: "clip.m4a",
      mime: "audio/mp4",
      kind: "audio",
      transcript: "草稿字",
      userDataDir: dir,
    });
    expect(written.relativeSrc.startsWith("./散步随想.assets/")).toBe(true);
    expect(written.marker).toContain(":::aiclaw-audio");
    expect(written.marker).toContain("草稿字");
    await access(path.join(dir, written.mediaPath));

    const withMarker = await updateReflection({
      path: created.path,
      body: `前一段\n\n${written.marker}\n\n后一段`,
      userDataDir: dir,
    });
    const moved = await moveReflection({ from: withMarker.path, toFolder: "主题A", userDataDir: dir });
    expect(moved.path).toBe("reflections/主题A/散步随想.md");
    await access(path.join(dir, "reflections", "主题A", "散步随想.assets", path.basename(written.mediaPath)));
    await expect(access(path.join(dir, "reflections", "inbox", "散步随想.assets"))).rejects.toBeTruthy();

    const tree = await listReflectionTree(dir);
    const theme = tree.find((node) => node.name === "主题A");
    expect(theme?.children?.some((node) => isAssetsDirNameLike(node.name))).toBeFalsy();

    await deleteReflection(moved.path, dir);
    await expect(access(path.join(dir, "reflections", "主题A", "散步随想.md"))).rejects.toBeTruthy();
    await expect(access(path.join(dir, "reflections", "主题A", "散步随想.assets"))).rejects.toBeTruthy();
  });

  it("formats audio marker and rewrites assets prefix", () => {
    expect(formatAudioMarker("id1", "./a.assets/x.m4a", "字")).toBe(
      ':::aiclaw-audio[id=id1 src="./a.assets/x.m4a"]\n字\n:::',
    );
    expect(rewriteAssetsPrefixInBody("见 ./旧.assets/a.jpg", "旧", "新")).toBe("见 ./新.assets/a.jpg");
  });

  it("deletes one media file but refuses while the note still references it", async () => {
    const dir = await setup();
    const created = await createReflection({
      title: "带录音",
      body: "正文",
      folder: "inbox",
      userDataDir: dir,
    });
    const written = await writeReflectionMedia({
      path: created.path,
      data: Buffer.from("fake-audio"),
      filename: "clip.m4a",
      kind: "audio",
      userDataDir: dir,
    });
    await updateReflection({ path: created.path, body: written.marker, userDataDir: dir });
    await expect(deleteReflectionMedia(written.mediaPath, dir)).rejects.toThrow(/仍在引用/);

    await updateReflection({ path: created.path, body: "正文", userDataDir: dir });
    await deleteReflectionMedia(written.mediaPath, dir);
    await expect(access(path.join(dir, written.mediaPath))).rejects.toBeTruthy();
  });

  it("crops, downsizes and compresses images on the way in", async () => {
    const dir = await setup();
    const created = await createReflection({
      title: "带图",
      body: "正文",
      folder: "inbox",
      userDataDir: dir,
    });
    const side = 2400;
    const noise = Buffer.alloc(side * side * 3);
    for (let i = 0; i < noise.length; i += 1) noise[i] = (i * 37 + (i >> 3) * 11) % 256;
    const raw = await sharp(noise, { raw: { width: side, height: side, channels: 3 } }).jpeg({ quality: 100 }).toBuffer();

    const written = await writeReflectionMedia({
      path: created.path,
      data: raw,
      filename: "screenshot.png",
      kind: "image",
      crop: { left: 0.25, top: 0.25, width: 0.5, height: 0.5 },
      userDataDir: dir,
    });

    expect(written.kind).toBe("image");
    expect(written.relativeSrc.endsWith(".jpg")).toBe(true);
    expect(written.bytes).toBeLessThanOrEqual(900 * 1024);
    expect(written.width).toBe(1200);
    expect(written.height).toBe(1200);
    const meta = await sharp(path.join(dir, written.mediaPath)).metadata();
    expect(meta.width).toBe(1200);
    expect(meta.height).toBe(1200);

    // 图片标记只是相对路径，不带尺寸参数
    expect(written.marker).toBe(`![](${written.relativeSrc})`);
  });

  it("keeps transparency by encoding as webp", async () => {
    const dir = await setup();
    const created = await createReflection({
      title: "透明图",
      body: "正文",
      folder: "inbox",
      userDataDir: dir,
    });
    const png = await sharp({
      create: { width: 400, height: 300, channels: 4, background: { r: 0, g: 0, b: 0, alpha: 0.5 } },
    }).png().toBuffer();
    const written = await writeReflectionMedia({
      path: created.path,
      data: png,
      filename: "logo.png",
      kind: "image",
      userDataDir: dir,
    });
    expect(written.relativeSrc.endsWith(".webp")).toBe(true);
    const meta = await sharp(path.join(dir, written.mediaPath)).metadata();
    expect(meta.hasAlpha).toBe(true);
    expect(meta.width).toBe(400);
  });

  it("rejects images that are not images", async () => {
    const dir = await setup();
    const created = await createReflection({
      title: "假图",
      body: "正文",
      folder: "inbox",
      userDataDir: dir,
    });
    await expect(writeReflectionMedia({
      path: created.path,
      data: Buffer.from("not an image at all"),
      filename: "x.png",
      kind: "image",
      userDataDir: dir,
    })).rejects.toThrow(/无法识别的图片/);
  });

  it("gives tree nodes an excerpt and a recursive note count", async () => {
    const dir = await setup();
    await createReflection({
      title: "长文",
      body: [
        "第一行正文。",
        "",
        ":::aiclaw-audio[id=a1 src=\"./x.assets/a.m4a\"]",
        "这段转写不该出现在摘要里",
        ":::",
        "",
        "![](./x.assets/p.jpg)",
        "",
        "## 小结",
        "**加粗**的收尾。",
      ].join("\n"),
      folder: "主题B/子夹",
      userDataDir: dir,
    });
    await createReflection({
      title: "短记",
      body: "只有一句话",
      folder: "主题B",
      userDataDir: dir,
    });

    const tree = await listReflectionTree(dir);
    const themeFolder = tree.find((node) => node.name === "主题B");
    expect(themeFolder?.noteCount).toBe(2);

    const subFolder = themeFolder?.children?.find((node) => node.name === "子夹");
    expect(subFolder?.noteCount).toBe(1);

    const note = subFolder?.children?.find((node) => node.kind === "file");
    expect(note?.excerpt).toBe("第一行正文。 小结 加粗的收尾。");
    expect(note?.excerpt).not.toContain(":::aiclaw-audio");
    expect(note?.excerpt).not.toContain("转写");

    const shortNote = themeFolder?.children?.find((node) => node.kind === "file");
    expect(shortNote?.excerpt).toBe("只有一句话");
  });

  it("does not keep an in-app history copy (v2 relies on NAS snapshots)", async () => {
    const dir = await setup();
    const created = await createReflection({
      title: "会丢正文",
      body: "第一版正文",
      folder: "inbox",
      userDataDir: dir,
    });
    await updateReflection({
      path: created.path,
      title: "会丢正文",
      body: "第二版正文",
      userDataDir: dir,
    });
    // v2 弃用 .reflection-history：应用内不再留快照，恢复完全依赖 NAS 快照 / 回收站。
    await expect(access(path.join(dir, ".reflection-history"))).rejects.toBeTruthy();

    // 空正文覆盖仍受保护：已有内容时不接受「清空式」保存。
    await updateReflection({ path: created.path, title: "会丢正文", body: "", userDataDir: dir });
    const still = await readReflection(created.path, dir);
    expect(still.body).toContain("第二版正文");

    await deleteReflection(created.path, dir);
    await expect(access(path.join(dir, ".reflection-history"))).rejects.toBeTruthy();
  });

  it("renames and deletes folders with their notes inside", async () => {    const dir = await setup();
    await mkdirReflection("主题A", dir);
    const created = await createReflection({
      title: "散步",
      body: "正文",
      folder: "主题A",
      userDataDir: dir,
    });

    const renamed = await renameReflectionFolder({ path: "reflections/主题A", name: "主题B", userDataDir: dir });
    expect(renamed.path).toBe("reflections/主题B");
    const movedDoc = await readReflection("reflections/主题B/散步.md", dir);
    expect(movedDoc.title).toBe("散步");

    await expect(renameReflectionFolder({ path: "reflections", name: "x", userDataDir: dir })).rejects.toThrow(/根目录/);
    await expect(deleteReflectionFolder("reflections", dir)).rejects.toThrow(/根目录/);

    await deleteReflectionFolder("reflections/主题B", dir);
    await expect(access(path.join(dir, "reflections", "主题B"))).rejects.toBeTruthy();
    expect(await listReflections({ userDataDir: dir })).toHaveLength(0);
    expect(created.path).toBe("reflections/主题A/散步.md");
  });

  it("renames folder and rewrites distill sources so summaries do not stay permanently stale", async () => {
    const dir = await setup();
    const note = await createReflection({
      title: "散步",
      body: "正文",
      folder: "认知",
      userDataDir: dir,
    });
    const body = `# 关于散步\n\n## 摘要\n\n走路让人清醒。\n\n## 来源\n\n- ${note.path}`;
    await writeDistill(
      "reflections",
      "散步主题.md",
      renderDistillDoc("dst-1", "2026-12-01T00:00:00.000Z", body),
      { userDataDir: dir },
    );

    await renameReflectionFolder({ path: "reflections/认知", name: "最近想法", userDataDir: dir });

    const raw = await readFile(path.join(dir, "distill", "reflections", "散步主题.md"), "utf-8");
    expect(parseSources(parseDistillDoc(raw).body)).toEqual(["reflections/最近想法/散步.md"]);
    // 摘要本身还留着：改名不该把缓存删掉，只该把指向修好。
    expect(parseDistillDoc(raw).id).toBe("dst-1");
  });

  it("renames a folder whose name only changes letter case", async () => {
    // macOS / Windows 的默认文件系统不区分大小写：`stat` 查到的其实是自己，
    // 以前会被误判成「已存在同名文件夹」。
    const dir = await setup();
    await mkdirReflection("Reading", dir);
    const renamed = await renameReflectionFolder({
      path: "reflections/Reading",
      name: "reading",
      userDataDir: dir,
    });
    expect(renamed.path).toBe("reflections/reading");
    expect(await readdir(path.join(dir, "reflections"))).toContain("reading");
  });

  it("refuses to delete or rename inbox: it is rebuilt on every read", async () => {
    const dir = await setup();
    await createReflection({ title: "甲", body: "正文", folder: "inbox", userDataDir: dir });

    // 真删了也会被 ensureReflectionsDirs 补回来，界面看到的就是「删除无效」，
    // 所以必须在接口层拒绝，而不是让它静默假成功。
    await expect(deleteReflectionFolder("reflections/inbox", dir)).rejects.toThrow(/默认文件夹/);
    await expect(renameReflectionFolder({ path: "reflections/inbox", name: "收件箱", userDataDir: dir })).rejects.toThrow(/默认文件夹/);

    expect(await readdir(path.join(dir, "reflections"))).toContain("inbox");
    expect(await listReflections({ userDataDir: dir })).toHaveLength(1);
  });
});

function isAssetsDirNameLike(name: string): boolean {
  return name.endsWith(".assets");
}
