export const PROFILE_HEADINGS = ["## 基本信息", "## 资料", "## 近况", "## 和我之间", "## 我的判断", "## 待核"] as const;

/**
 * 旧版把这一栏叫「个人资料」。新名字与人物页上的「资料」卡一致，
 * 也避免和「基本信息」只差两个字、读起来像同一块内容的两种画法。
 * 读旧文件时按别名认，写盘一律写新名。
 */
export const LEGACY_PROFILE_HEADINGS: Record<string, string> = {
  "## 个人资料": "## 资料",
};

/**
 * 基本信息的固定槽位。
 *
 * 这里只放「一定能填一个值」的维度；填不进去的分类（猫的名字、忌口）走
 * `facts`，同样是这一段里的 `- 名称：内容` 行，只是 key 由人自己起。
 * 两者合起来才是完整的「基本信息」，模型和人读写的是同一份。
 */
export const BASIC_ITEMS = [
  "称呼",
  "昵称",
  "简称",
  "关系",
  "如何认识",
  "身份或工作",
  "所在",
  "生日",
  "联系方式",
] as const;

/** 由 `meta.json` 的类型字段渲染；其余 key 落到 `facts`。 */
export const IDENTITY_ITEMS = ["关系", "如何认识", "身份或工作", "所在", "生日", "联系方式"] as const;

export const EMPTY_PROFILE = `---
schemaVersion: 1
---

## 基本信息
- 称呼：
- 昵称：
- 简称：
- 关系：
- 如何认识：
- 身份或工作：
- 所在：
- 生日：
- 联系方式：

## 资料

无

## 近况

无

## 和我之间

无

## 我的判断

无

## 待核

无
`;

export const EMPTY_DIGEST = `---
schemaVersion: 1
---
`;

/**
 * 当前判断的上限（plan_people_reply §4）：整篇替换，不是追加。
 * 超限时这次**不替换**——宁可保留旧的短判断，也不写进一份长文。
 */
export const CURRENT_CHAR_LIMIT = 1500;

/** 当前判断的初始文件：只有版本头，与 `digest.md` 同构。 */
export const EMPTY_CURRENT = `---
schemaVersion: 1
---
`;

/** 去掉版本头后的正文。上限按正文算，不把 frontmatter 计入 1500 字。 */
export function currentBody(markdown: string): string {
  return stripFrontmatter(markdown).trim();
}

/**
 * 去掉 YAML 版本头（`---\n schemaVersion: 1 \n---`）。
 *
 * 版本头是给迁移用的，不是内容。三个地方必须用它：
 * 1. 送进模型的「已有摘要」——原来直接把整份 `digest.md` 贴进提示词，
 *    模型看到 `---` / `schemaVersion: 1` 就照着抄，于是气泡里先出现一条
 *    分割线、下面一行 `schemaVersion: 1`；
 * 2. 模型回复落盘前——同一个原因，抄回来的版本头不能再写进文件；
 * 3. 客户端展示——旧数据里已经混进去的那几份也得显示干净。
 *
 * 只剥离开头那一块，正文里的 `---`（分割线）不动。
 */
export function stripFrontmatter(markdown: string): string {
  return markdown.replace(/^\uFEFF?---\r?\n[\s\S]*?\r?\n---\r?\n?/, "");
}

/**
 * 连正文中段那份抄进来的版本头一起清掉。
 *
 * `stripFrontmatter` 只管开头；但旧数据里已经有模型把版本头抄在第二段的
 * 情况（开头那份之后）。这里按行剔：`---` 紧邻 `schemaVersion: N` 才算
 * 版本头，用户自己写的分割线不动。
 */
export function stripVersionHeaderNoise(markdown: string): string {
  const lines = stripFrontmatter(markdown).split("\n");
  const kept: string[] = [];
  for (let i = 0; i < lines.length; i += 1) {
    const line = lines[i].trim();
    if (/^schemaVersion\s*:\s*\d+$/.test(line)) {
      if (kept.length > 0 && kept[kept.length - 1].trim() === "---") kept.pop();
      if (i + 1 < lines.length && lines[i + 1].trim() === "---") i += 1;
      continue;
    }
    kept.push(lines[i]);
  }
  return kept.join("\n").replace(/\n{3,}/g, "\n\n").trim();
}

export function profileHeadingsComplete(markdown: string): boolean {
  // 旧档案里这一栏还叫「个人资料」：读旧文件时按别名认，但新写入一律用新名。
  const normalized = Object.entries(LEGACY_PROFILE_HEADINGS).reduce(
    (text, [from, to]) => text.split(from).join(to),
    markdown,
  );
  if (!PROFILE_HEADINGS.every((heading) => normalized.includes(heading))) return false;
  return BASIC_ITEMS.every((item) => new RegExp(`^- ${item}：`, "m").test(markdown));
}

/** 归一化行数：去 BOM、CRLF → LF、忽略纯空白行（plan §3.3）。 */
export function countNormalizedLines(markdown: string): number {
  return markdown
    .replace(/^\uFEFF/, "")
    .replace(/\r\n?/g, "\n")
    .split("\n")
    .filter((line) => line.trim().length > 0)
    .length;
}

/** 新内容行数是否不到旧内容的一半（用于挡住「AI 把档案砍掉一半」）。 */
export function shrinksByHalf(previous: string, next: string): boolean {
  const before = countNormalizedLines(previous);
  const after = countNormalizedLines(next);
  if (before === 0) return false;
  return after < before / 2;
}

/** 用户要求压缩时放行：提案 summary 或编辑说明里显式写「精简」。 */
export function summaryAllowsCondense(summary: string | undefined): boolean {
  return typeof summary === "string" && summary.includes("精简");
}

export function profileField(markdown: string, name: string): string {
  // 这里必须是 `[^\n]*` 而不是 `\s*`。
  //
  // `\s` 包含换行，而 `$` 在 `m` 模式下能匹配行尾——两者一组合，空字段就会
  // **跨行吃掉下一行**：`- 昵称：` 后面为空时，`\s*(.*)$` 会越过换行把
  // `- 简称：` 当成昵称的值。于是 meta.json 里出现 `"- 简称："` 这种幽灵名字，
  // 保存档案时撞上名字唯一性校验，报出一句莫名其妙的「已经有这个人」。
  // 用 `[^\n]*` 把匹配锁定在同一行。
  const match = markdown.match(new RegExp(`^- ${escapeRegExp(name)}：[ \\t]*([^\\n]*)$`, "m"));
  return match?.[1]?.trim() ?? "";
}

export function splitNameList(value: string): string[] {
  const seen = new Set<string>();
  const names: string[] = [];
  for (const part of value.split("、")) {
    const name = part.trim();
    if (!name || seen.has(name)) continue;
    seen.add(name);
    names.push(name);
  }
  return names;
}

export function namesFromProfile(markdown: string): { name: string; nicknames: string[]; shortNames: string[] } {
  return {
    name: profileField(markdown, "称呼"),
    nicknames: splitNameList(profileField(markdown, "昵称")),
    shortNames: splitNameList(profileField(markdown, "简称")),
  };
}

export function profileWithName(markdown: string, name: string): string {
  return markdown.replace(/^(- 称呼：)\s*$/m, `$1${name}`);
}

export function replaceUneditedName(markdown: string, oldName: string, newName: string): string {
  const pattern = new RegExp(`^(- 称呼：)\\s*${escapeRegExp(oldName)}\\s*$`, "m");
  if (!pattern.test(markdown)) return markdown;
  return markdown.replace(pattern, `$1${newName}`);
}

function escapeRegExp(value: string): string {
  return value.replace(/[.*+?^${}()|[\]\\]/g, "\\$&");
}
