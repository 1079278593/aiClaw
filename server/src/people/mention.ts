/**
 * 人物对话这一轮「提到了谁」的判定与文案。
 *
 * 只读：不写边表、不写档案、不创建人物。提到一个人名不会让库里多出一个人。
 *
 * 顺序：先把这一轮输入里出现的称呼对上人物，再拿这个人的短卡片，
 * 最后查「当前人 — 他」这一条边。关系不是门禁——没拉过边也照样给短卡片，
 * 否则你说出一个还没录关系的人，模型仍然不知道他是谁。
 *
 * 匹配用内存标签索引（`labels.ts`），不逐人读档案。
 *
 * ## 多命中怎么办
 *
 * 阶段 1 是「不注入，只记 debug」。阶段 2 改成把候选交给界面，由人点一个：
 * 人比任何消歧规则都准，而且他知道自己刚才想的是谁。
 * 消歧规则仍然保留，用于两种情况：
 * 1. 客户端不支持这条事件（老版本）：退回阶段 1 的行为。
 * 2. 候选里只有一个和当前人有边：那就是答案，不必打扰人。
 */

import { findLinkBetween, linksTouching, otherEnd, type PersonLink } from "./links.js";
import { matchPersonLabels } from "./labels.js";
import { readPerson, type Person } from "./store.js";
import { logger } from "../logger/index.js";

export type MentionCandidate = {
  personId: string;
  name: string;
  /** 相对使用者的关系（`profile.md` 的「关系」），可能为空。 */
  relation: string;
  /** 命中的称呼，按长度降序。 */
  labels: string[];
  /** 与当前人有边时为该边的类型，没有边为空。界面据此排序与标注。 */
  linkType: string;
};

export type MentionContext = {
  /** 直接拼进系统后缀的行，已含 `- ` 前缀。空数组表示这一轮没有点名。 */
  lines: string[];
  /** 命中的那个人，给日志与后续扩展用。 */
  person?: Person;
  /** 唯一命中且确实有边时才存在。 */
  link?: PersonLink;
  /**
   * 命中多人且无法自动裁决时的候选。非空表示**没有注入**，等客户端选。
   * 阶段 1 的纯文本客户端拿不到选择条，会走 `lines` 为空的旧行为。
   */
  candidates?: MentionCandidate[];
};

/**
 * 自动消歧，顺序就是「多大把握」：
 *
 * 1. 只有一个命中 → 就是他。
 * 2. 只有一个和当前人有边 → 多半是在说这个人。
 * 3. 命中标签长度严格最长且唯一（「小雨点」比「小雨」具体）→ 取最具体的那一个。
 * 4. 都拿不准 → 交给人选。
 *
 * 全库标签唯一只在写入路径上保证，不能当不变式：一个称呼可能是别人昵称的
 * 子串（「小雨」⊂「小雨点」）。这类只有包含关系才产生的多命中，靠 3 收敛。
 */
async function narrowByLink(
  matches: Array<{ personId: string; labels: string[] }>,
  currentId: string,
  userDataDir?: string,
): Promise<{ personId: string; labels: string[] } | undefined> {
  if (matches.length === 0) return undefined;
  if (matches.length === 1) return matches[0];
  // 只读一次边表：命中的可能有好几个人，逐个查就是把同一份文件读好几遍。
  const links = await linksTouching(currentId, userDataDir);
  const linked = matches.filter((match) => links.some((link) => otherEnd(link, currentId) === match.personId));
  if (linked.length === 1) return linked[0];

  // 更长的那一个更具体：「小雨点」指的是「小雨点」那个人，不是「小雨」。
  // `matches` 已按最长标签降序，这里只在严格大于时才收敛；
  // 两个人标签一样长（各有一个两字称呼）就还是没法判断。
  const longest = matches[0].labels[0]?.length ?? 0;
  const next = matches[1]?.labels[0]?.length ?? 0;
  if (longest > next) return matches[0];
  return undefined;
}

/** 把命中的 id 补成界面能直接渲染的候选（名字、关系、边类型）。 */
async function buildCandidates(
  matches: Array<{ personId: string; labels: string[] }>,
  currentId: string,
  userDataDir?: string,
): Promise<MentionCandidate[]> {
  const out: MentionCandidate[] = [];
  for (const match of matches) {
    try {
      const person = await readPerson(match.personId, userDataDir);
      const link = await findLinkBetween(currentId, match.personId, userDataDir);
      out.push({
        personId: match.personId,
        name: person.name || match.labels[0] || match.personId,
        relation: person.relation?.trim() ?? "",
        labels: match.labels,
        linkType: link?.relationType ?? "",
      });
    } catch {
      // 刚被删：不列进候选，也不让整轮失败。
    }
  }
  // 与当前人有边的排前面：多数情况下人想说的就是那一个。
  // 同档内按 id 排，顺序稳定：`readdir` 的返回顺序不保证，候选每次换位置会让人点错。
  return out.sort((a, b) => (b.linkType ? 1 : 0) - (a.linkType ? 1 : 0) || a.personId.localeCompare(b.personId));
}

/**
 * 判定这一轮输入里点名的另一个人，并拼好要注入的行。
 *
 * @param text          实际送进模型的正文（超长时已截断），不是原始全文。
 * @param currentId     当前正在聊的人。他不会作为「提到的人」注入。
 * @param chosenId      上一轮用户在候选里点的那个人。有值就直接用他，
 *                      不再猜名字——人已经明确说了是谁。
 */
export async function buildMentionLines(options: {
  text: string;
  currentId: string;
  chosenId?: string;
  userDataDir?: string;
}): Promise<MentionContext> {
  const body = options.text ?? "";
  const chosen = `${options.chosenId ?? ""}`.trim();
  const usableChosen = chosen && /^[A-Za-z0-9]+$/.test(chosen) && chosen !== options.currentId ? chosen : undefined;

  const matches = body.trim()
    ? await matchPersonLabels(body, {
      excludePersonId: options.currentId,
      userDataDir: options.userDataDir,
    })
    : [];

  if (matches.length > 0) {
    const hit = await narrowByLink(matches, options.currentId, options.userDataDir);
    if (hit) {
      const composed = await composeFor(hit.personId, options.currentId, options.userDataDir);
      if (composed) return composed;
    }

    // 多命中且无法裁决：不注入，把候选交出去。仍记一条 debug，
    // 因为「为什么模型没认出这个人」是常见排障问题。
    const candidates = await buildCandidates(matches, options.currentId, options.userDataDir);
    if (candidates.length > 1) {
      logger.debug(
        `person mention ambiguous in ${options.currentId}: ${candidates
          .map((item) => `${item.personId}(${item.labels.join("/")})`)
          .join(", ")}`,
      );
      return { lines: [], candidates };
    }
    // 只剩一个候选（别的都刚被删）：走选定路径或按唯一候选给。
    const fallbackId = usableChosen ?? candidates[0]?.personId;
    return fallbackId ? (await composeFor(fallbackId, options.currentId, options.userDataDir)) ?? { lines: [] } : { lines: [] };
  }

  // 这句话里没有能对上的称呼（「他说他老婆」）。用上一轮人选过的那个。
  // 名字优先于选定：说了「张三」就不该还按上次选的人算。
  if (usableChosen) {
    const picked = await composeFor(usableChosen, options.currentId, options.userDataDir);
    if (picked) return picked;
    // 那个人已经被删了：当作没有选定，不让一次过期选择卡住这一轮。
  }

  return { lines: [] };
}

/** 为唯一确定的一个人拼短卡片与关系行。读不到人返回 `undefined`。 */
async function composeFor(
  personId: string,
  currentId: string,
  userDataDir?: string,
): Promise<MentionContext | undefined> {
  let person: Person;
  try {
    person = await readPerson(personId, userDataDir);
  } catch {
    return undefined;
  }

  const lines: string[] = [];
  const name = person.name || personId;
  const relation = person.relation?.trim();
  lines.push(relation ? `- ${name}。和我的关系：${relation}` : `- ${name}。`);

  const link = await findLinkBetween(currentId, personId, userDataDir);
  if (link) {
    let currentName = currentId;
    try {
      currentName = (await readPerson(currentId, userDataDir)).name || currentId;
    } catch {
      // 读不到就用 id，不因此少一行。
    }
    const note = link.note?.trim();
    const base = `- ${name} 与当前人（${currentName}）：${link.relationType}`;
    lines.push(note ? `${base}。${/[。！？.!?]$/.test(note) ? note : `${note}。`}` : `${base}。`);
  }

  return { lines, person, link };
}
