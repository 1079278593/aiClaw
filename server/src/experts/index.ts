/**
 * 领域（专家）注入：`knowledge_base/<领域>/rules.md` + `index.md` → 一个系统块。
 *
 * 设计见 `docs/plan_experts.md` §2 / §3。三条硬约束：
 * 1. **只拼一个块**。预算装配不做块间淘汰，超限只丢这一块，所以规则和目录必须
 *    分开封顶后再合起来：`index.md` 写长了不能连带把同块的规则挤掉。
 * 2. **超限整段不带，绝不截断**。半段立场比没有立场更危险。
 * 3. **路径由服务端拼**。现有知识库目录里用的是 `[文章.md](文章.md)` 这种相对
 *    链接，而 `read` 只认数据根下的完整相对路径；不写前缀，勾选就只剩规则，
 *    正文永远打不开。
 */

import fs from "node:fs/promises";
import path from "node:path";
import { getPaths } from "../config/paths.js";
import { logger } from "../logger/index.js";
import { estimateTokens } from "../chat/context-budget.js";

/** 整块上限：勾选带来的固定前缀不能无限膨胀（plan §3）。 */
export const EXPERTS_TOKEN_MAX = 2000;

/** 单个 `rules.md` 上限。超了这一段整段不注入（规则和目录都不带）。 */
export const EXPERT_RULES_TOKEN_MAX = 1200;

/** 单个 `index.md` 上限。超了只把目录换成一行提示，规则照常注入。 */
export const EXPERT_INDEX_TOKEN_MAX = 800;

/** 一条会话最多勾几个。接口层拒绝更多，不静默换掉其中一个。 */
export const EXPERTS_MAX = 2;

/** 目录上限：防病态文件名。目录名是中文时 64 字符足够。 */
const EXPERT_ID_MAX_LENGTH = 64;

/**
 * 领域 id 必须是单一路径段。
 *
 * 只检查「目录存在」挡不住 `../people`：拼出来之后的路径会落到别的目录。
 * 控制字符一并拒绝，避免日志与提示词里出现不可见字符。
 */
export function isValidExpertId(id: unknown): id is string {
  if (typeof id !== "string") return false;
  if (!id.length || id.length > EXPERT_ID_MAX_LENGTH) return false;
  if (id === "." || id === "..") return false;
  if (id.includes("/") || id.includes("\\")) return false;
  // eslint-disable-next-line no-control-regex
  if (/[\u0000-\u001f\u007f]/.test(id)) return false;
  return true;
}

/**
 * 把会话上存的名单收敛成可用的 id 列表。
 *
 * 读路径上也做一次：文件是人可改的，写进去的字段不保证合法。
 * 超过 2 个时取前 2 个——接口层该拒绝，这里只保证不把整轮搞坏。
 */
export function normalizeExpertIds(value: unknown): string[] | undefined {
  if (!Array.isArray(value)) return undefined;
  const seen = new Set<string>();
  const out: string[] = [];
  for (const item of value) {
    if (!isValidExpertId(item) || seen.has(item)) continue;
    seen.add(item);
    out.push(item);
    if (out.length >= EXPERTS_MAX) break;
  }
  return out.length > 0 ? out : undefined;
}

/**
 * 可勾选的领域：`knowledge_base/` 下存在且非空 `rules.md` 的子目录。
 *
 * 判据只看 = `rules.md` 非空。没有它的目录（含安装模板里的「示例」）不出现在
 * 列表里——那些只是知识库，没有自己的立场。`index.md` 可以没有。
 */
export async function listExpertDomains(userDataDir?: string): Promise<Array<{ id: string; hasIndex: boolean }>> {
  const base = knowledgeBaseDir(userDataDir);
  let entries;
  try {
    entries = await fs.readdir(base, { withFileTypes: true });
  } catch {
    return [];
  }

  const out: Array<{ id: string; hasIndex: boolean }> = [];
  for (const entry of entries) {
    if (!entry.isDirectory() || !isValidExpertId(entry.name)) continue;
    const dir = path.join(base, entry.name);
    const rules = (await fs.readFile(path.join(dir, "rules.md"), "utf-8").catch(() => "")).trim();
    if (!rules) continue;
    const hasIndex = (await fs.readFile(path.join(dir, "index.md"), "utf-8").catch(() => "")).trim().length > 0;
    out.push({ id: entry.name, hasIndex });
  }
  return out.sort((a, b) => a.id.localeCompare(b.id, "zh-CN"));
}

/**
 * `rules.md` 的首段。这句不是客套：不写清何时去读文件，模型会拿目录那一行直接
 * 回答，勾选就只剩「语气」没有「事实」（plan_experts §2）。
 */
/**
 * 新建领域时的 `rules.md`。
 *
 * 勾选要改变的是「怎么看、怎么答」，不是先把模型支去读文件。
 * 四段都写满才算一份立场；括号里是例子，建好后改成这个领域自己的话。
 * 读文章放在最后：只用到已写过的话术或结论时才去 read。
 */
export const EXPERT_RULES_TEMPLATE = `## 身份
（这个领域里你是谁。例如情感：见过很多关系，懂试探、拉扯、台阶和没说出口的需求。不是心理医生，也不代替用户做决定。）

## 先看什么
（看一句对话时先拆什么。例如：字面、语气、对方想要什么、在躲什么、处在关系的哪一步。可以根据行为推断对方可能的想法，但要说明这是推测、依据和反例。）

## 回答形状
（回答长什么样。例如：这句背后可能是什么；这样回会怎样；两到三个可发出去的回法，标出风险；不要回的那种。要句子，不要写文章。）

## 禁止
（明确不许的回法。例如：把一次回复速度当成喜欢程度，把拒绝解释成欲擒故纵，用性别刻板印象替代证据。可以分析试探、拉扯、策略性表达、施压和操控的机制、短期效果与长期代价；只有在用户明确要求比较方案时才讨论高压做法。涉及欺骗、骚扰、报复或绕过明确拒绝时，不把它包装成可靠策略。）

用到这个领域里已经写过的话术或结论时，再按目录用 read 打开对应文件。目录里的一句话不是正文。
`;

/**
 * 人物会话勾了领域时，加在领域块后面的一句。
 *
 * 领域立场对所有勾选会话都一样。人物会话多出来的是任务：
 * 帮用户回这一个具体的人，而不是上一段与这个人无关的课。
 */
export const PERSON_EXPERT_TASK =
  "这一轮是在帮用户回复这一个具体的人。先看这个人的原文和档案，再用上面的领域立场。按立场里的「回答形状」来写，不要改成与这个人无关的泛泛建议。";

export const GLOBAL_EXPERT_TASK =
  "这一轮是在帮用户跨人物整理关系事项。用户若限定‘只处理待回复’，先用 get_people_overview 的 repliesOnly=true，再只回答确有依据的待回复；不要在结尾追加主动联系、行程协调或观察清单。用户说已经都回复后，用一句话收住。用户问开放式‘今天该和谁聊’时，才比较主动事项，并给出证据和不确定性。";

/** 新建领域时的空目录表。只有表头，不预置行——自动补行会冲掉人写的那一句话。 */
export const EXPERT_INDEX_TEMPLATE = `# 目录

| 文件 | 说明 |
|------|------|

`;

export class ExpertCreateError extends Error {
  constructor(message: string, readonly statusCode = 400) {
    super(message);
    this.name = "ExpertCreateError";
  }
}

/**
 * 新建领域：目录、`rules.md`、`index.md` 一次建好（plan_experts §2.1）。
 *
 * 「只做一次」是硬约束：三者任一已存在就拒绝，不覆盖。人改过的立场不能被模板
 * 盖掉；自动补 `index.md` 的行同理。之后这两个文件只在文档浏览器里改。
 */
export async function createExpertDomain(id: unknown, userDataDir?: string): Promise<{ id: string }> {
  if (!isValidExpertId(id)) throw new ExpertCreateError("领域名不合法：不能为空、不能含 / 或 \\，也不能是 . 或 ..");
  const base = knowledgeBaseDir(userDataDir);
  const dir = path.join(base, id);

  const exists = async (file: string) => fs.access(file).then(() => true).catch(() => false);
  if (await exists(dir)) throw new ExpertCreateError(`领域「${id}」已存在`, 409);
  if (await exists(path.join(dir, "rules.md")) || await exists(path.join(dir, "index.md"))) {
    throw new ExpertCreateError(`领域「${id}」已存在`, 409);
  }

  await fs.mkdir(dir, { recursive: true });
  // wx：再挡一次并发创建。上面两次检查之间可能有人抢先建好。
  try {
    await fs.writeFile(path.join(dir, "rules.md"), EXPERT_RULES_TEMPLATE, { encoding: "utf-8", flag: "wx" });
    await fs.writeFile(path.join(dir, "index.md"), EXPERT_INDEX_TEMPLATE, { encoding: "utf-8", flag: "wx" });
  } catch (error) {
    if ((error as NodeJS.ErrnoException).code === "EEXIST") {
      throw new ExpertCreateError(`领域「${id}」已存在`, 409);
    }
    throw error;
  }

  logger.info(`expert domain created: ${id}`);
  return { id };
}

export type ExpertDomain = {
  id: string;
  /** 规范化后的目录绝对路径。 */
  dir: string;
  rules: string;
  /** 空串表示没有 `index.md` 或文件为空。 */
  index: string;
  /** 这一段是否真的进了块，以及没进的原因。 */
  skipped?: "no-rules" | "rules-too-large" | "unsafe";
  /** 目录被丢弃时（超限）为 true；`index#text` 此时已换成提示行。 */
  indexDropped?: boolean;
};

export type ExpertsBlock = {
  /** 注入用文本；空串表示这一轮不带领域块。 */
  text: string;
  tokens: number;
  /** 实际进块的领域（按勾选顺序）。 */
  domains: ExpertDomain[];
  /** 整块没进的原因。 */
  skipped?: "no-domains" | "too-large";
};

function knowledgeBaseDir(userDataDir?: string): string {
  return getPaths(userDataDir).knowledgeBase;
}

/**
 * 解析并读取一个领域。目录不存在、`rules.md` 缺失或为空都返回 `skipped`，
 * 由调用方决定「跳过这一段，另一段仍在」。
 */
export async function readExpertDomain(id: string, userDataDir?: string): Promise<ExpertDomain> {
  const base = path.resolve(knowledgeBaseDir(userDataDir));
  const dir = path.resolve(base, id);
  // 纵深防御：即使 isValidExpertId 漏了某类输入，也不许解析到 base 之外。
  if (!isValidExpertId(id) || (dir !== base && !dir.startsWith(base + path.sep))) {
    return { id, dir, rules: "", index: "", skipped: "unsafe" };
  }

  const rules = (await fs.readFile(path.join(dir, "rules.md"), "utf-8").catch(() => "")).trim();
  if (!rules) return { id, dir, rules: "", index: "", skipped: "no-rules" };
  if (estimateTokens(rules) > EXPERT_RULES_TOKEN_MAX) {
    // 规则超限：这一段整段不带，目录也不带。截半段立场会误导行为。
    return { id, dir, rules: "", index: "", skipped: "rules-too-large" };
  }

  const index = (await fs.readFile(path.join(dir, "index.md"), "utf-8").catch(() => "")).trim();
  const domain: ExpertDomain = { id, dir, rules, index };
  if (index && estimateTokens(index) > EXPERT_INDEX_TOKEN_MAX) {
    // 目录超限只丢目录，规则留下——只设整块上限时会把规则一起挤掉。
    domain.indexDropped = true;
  }
  return domain;
}

/**
 * 一个领域的块片段。
 *
 * 首行写明绝对可用的读取路径：`knowledge_base/<id>/<文件名>`。
 * 这一行由服务端拼，不从 `index.md` 里摘（那里的相对链接对 `read` 无效）。
 */
export function formatExpertDomain(domain: ExpertDomain): string {
  const lines: string[] = [];
  lines.push(`<专家 领域="${domain.id}">`);
  lines.push(
    `文章在 knowledge_base/${domain.id}/。只有用到具体话术或已写过的结论时才 read，路径写成 knowledge_base/${domain.id}/<文件名>，不要用目录里的相对链接。平时按下面的立场回答。`,
  );
  lines.push("");
  lines.push(domain.rules);
  lines.push("");
  lines.push("目录：");
  if (domain.indexDropped) lines.push("目录超限，未注入");
  else if (domain.index) lines.push(domain.index);
  else lines.push("这个领域没有目录");
  lines.push("</专家>");
  return lines.join("\n");
}

/**
 * 装配整块。按勾选顺序拼接，合计超 `EXPERTS_TOKEN_MAX` 时**整块不带**。
 *
 * 不抛异常：领域目录是用户可改的，读失败只该让这一轮少一块，不该让对话开不起来。
 */
export async function buildExpertsBlock(
  ids: unknown,
  options: { userDataDir?: string } = {},
): Promise<ExpertsBlock> {
  const normalized = normalizeExpertIds(ids) ?? [];
  if (normalized.length === 0) return { text: "", tokens: 0, domains: [], skipped: "no-domains" };

  const read = await Promise.all(normalized.map((id) => readExpertDomain(id, options.userDataDir)));
  const domains = read.filter((domain) => !domain.skipped);
  for (const domain of read) {
    if (!domain.skipped) continue;
    if (domain.skipped === "unsafe") logger.warn(`experts: refused path segment "${domain.id}"`);
    else logger.info(`experts: domain "${domain.id}" not injected (${domain.skipped})`);
  }
  if (domains.length === 0) return { text: "", tokens: 0, domains: [], skipped: "no-domains" };

  const text = domains.map(formatExpertDomain).join("\n\n");
  const tokens = estimateTokens(text);
  if (tokens > EXPERTS_TOKEN_MAX) {
    logger.info("experts: block dropped, too large", { tokens, max: EXPERTS_TOKEN_MAX, ids: domains.map((item) => item.id) });
    return { text: "", tokens: 0, domains: [], skipped: "too-large" };
  }
  return { text, tokens, domains };
}
