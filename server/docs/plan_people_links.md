# 人物：人与人的边，以及对话里怎么用

> 状态：**阶段 1、阶段 2 都已落地**（边表、称呼索引、对话注入、API、移动端与 Web 关系卡；
> 多命中选择条、按轮注册的 `get_person_summary`）。
> 写于 2026-12，同月按「独立边表 + 先对上人物再查边」改过一版。
> 不改心得、不改统一记忆、不上图数据库、不做关系网可视化。

本文是开工说明。第 6 节是阶段 1，第 7 节是阶段 2。

---

## 0. 要解决的事

点进一个人跟模型说话时，模型只看得到这个人自己的档案和当前判断（`buildPersonContextSuffix`）。这句话里出现另一个已建档的人，它不知道是谁，也不知道和当前这个人是什么关系。

做成两件事：

1. 两个已建档的人之间，可以有一条双方共用的边：类型加一句说明。
2. 对话里出现名字、昵称或简称时，先对上人物，再查这张边表。对上唯一一个人，就把这个人的短卡片，以及「当前人与他」那一行，放进这一轮。

不做的事：

- 社交网络式大图、力导向布局、社区发现。图是查询的形状（谁和谁相连），存储仍是一张边列表。
- Neo4j、SQLite 或任何独立图库。人物规模是几十到一两百，一个 JSON 文件够用。
- 把边写进某个人的 `meta.json`。保存档案会整文件重写，边放进去就会被抹掉，也查不了「含这个 id 的边」。
- 聊天里提到人名就自动插一行边。边只在人物页上手动添加。
- 不对称类型（上下级、师生、客户、介绍人）和「谁是这一方」。暂时用不上。真要记，写进 note。
- 待核、`confirmed`、`strength`、`status`、有效期、来源原文 id。能写进表里的边都是手动加的，都可以注入。
- 为这张表上 SQLite 或图数据库。一人一对一行，全表几百条，过滤类型用读文件就够。
- 另做别名表。匹配用现成的 `personLabels`（名字、昵称、简称）。
- 把称呼抄进边表，好让「从关系查名字」。名字只有一个真相：`profile.md`。
- 为匹配每轮 `listPeople` 并逐人解析档案。用进程内标签索引，冷启动付一次，之后为零。
- 再落一份 `_labels.json`。内存索引够用，多一个派生文件就多一处会不一致。
- 关系当门禁：A 和 B 之间没有边就不给 B 的短卡片。
- 注入 B 的其它边。阶段 1 只给「当前人 — B」这一行，B 连的别人不进这一轮。
- 同名自动合并。默认注入二度、三度。

---

## 1. 两层关系，不要混
| 层 | 存在哪 | 含义 |
|---|---|---|
| 他是你的谁 | `profile.md`「## 基本信息」里的「关系」那一行（`readPerson` 解析出来的 `relation`） | 只相对使用者。继续用现有编辑资料改它 |
| 他和另一个人 | `people/links.json`，见第 2 节 | 两端都是人物 id。不写进任何一边的 `profile.md` |

`relation` 不是边的一种。咨询时「你和他的关系」已经在档案里。边只回答「这两个人彼此是什么关系」。没有边时，短卡片仍然可以注入。边是加分，不是进门条件。

---

## 2. 数据

边表是数据目录下的 `people/links.json`，形状 `{ "links": PersonLink[] }`。文件不存在当作空表。读写集中在新模块 `server/src/people/links.ts`，人物 `savePerson` 不碰这个文件。

```ts
type PersonLink = {
  id: string;
  personIdA: string;          // 两个已有人物 id，写入时按字符串排序
  personIdB: string;          // 保证 A—B 与 B—A 是同一行
  relationType: PersonLinkType;
  note?: string;              // 一句，写入时截断到 80 字
  createdAt: string;
  updatedAt: string;
};

type PersonLinkType = "家人" | "伴侣" | "朋友" | "同事" | "同学" | "邻居" | "合作";
```

这七种都是对称的，两端没有主次。小 A 和小 B 的页面读的是同一行，在哪一边改都是改这一行。

规范化（`normalizeLinks`，整表读入和每次写入都走）：

- `personIdA`、`personIdB` 必须匹配 `^[A-Za-z0-9]+$`，且彼此不相等。写入时若顺序反了，交换后再存。
- 写入接口拒绝不存在的人物 id。规范化本身只丢格式非法的项。
- `relationType` 不在词表里则整条丢弃。
- `note` trim 后最长 80 字，空则删除该字段。
- 同一对人物只留一条边。键是排序后的 `(personIdA, personIdB)`，不含类型。后写的覆盖类型、note 和 `updatedAt`。两人之间不并存两行；要改类型就改这一行。
- 全表最多 300 条。超出拒绝这次写入，不要静默截断。

`deletePerson` 删掉人物目录之后，从这张表去掉任一端等于被删 id 的行，再写回 `links.json`。

写入用 `writeFileAtomic`，并且整个文件走一条模块级串行队列（与 `withPersonLock` 同样的写法，只是锁的是这张表而不是某个人）。两个请求同时改不同的人时，读-改-写不排队就会互相覆盖。

`listPeople` 扫的是 `people/` 目录下的所有名字。`links.json` 也在这个目录里，今天是靠 `readPerson` 抛 404 后被过滤掉的。要改成先按 `^[A-Za-z0-9]+$` 过滤目录名再读，别让每次列表都为这个文件抛一次异常。

列表接口 `GET /api/people` 不带边，也不为边去读人物名字。

### 名单索引（内存，不落盘）

对话匹配要「这句话里出现了库里哪个人的称呼」。如果每轮都 `listPeople` 再逐人解析 `profile.md`，一两百人就是每轮 2N 次文件读，数据目录在 NAS 上不可接受。也不能把称呼抄回 `meta.json`——那是两份真相，模型用 `write`/`edit` 直接改档案时就对不上。

**不新建派生文件。** 先写成 `people/_labels.json`（带 `version`、`mtimeMs`、原子写、启动校准）是把「一次冷启动扫描」放大成了永久要维护的第二份派生数据：多一个文件格式、多一条写路径、多一个会不一致的地方。现在的做法只要内存：

- 进程内 `Map<id, string[]>`，第一次用时构建：`readdir(people)` 一次，逐个 `readPerson`（一人 2 次小文件读）。这是**每进程一次**，不是每轮一次。冷启动后第一轮对话付这笔账，之后为零。
- 构建失败（NAS 抖动、权限）时本轮匹配直接跳过，不注入。仍然不要退回「每轮全量扫」——那正是要消除的东西。下一次用到时再试。
- 写入失效：所有会动 `profile.md` 的入口在写完后调 `refreshLabel(id)`（只重读这一个人的档案、更新内存那一项；`deletePerson` 删项）。清单（已按 `grep "profile\.md"` 核对，共 4 处，不含测试）：
  - `store.ts` `createPerson`（建目录时写空档案）
  - `store.ts` `saveProfileDocument`（人点保存；`writeProfileIfComplete` 只是它的前置校验，整理带 `<<<档案>>>` 也走这里，**不需要**再挂一次）
  - `profile-meta.ts` `updateBasicSection`（`updatePersonMeta` 经它，改「基本信息」）
  - `tools/file-tools.ts` `write` / `edit` 命中 `people/<id>/profile.md`（模型可以直接改档案，这是 `profile-meta.ts` 注释里点名的那条路径）
- 外部改动兜底：`fs.watch(people/)` 递归监听，按 id 失效重读，事件只当提示（与 `index/watcher.ts` 同一套约定：不看事件内容，重算那一项）；watcher 不可用只记 debug 日志。最坏是匹配滞后到下次进程启动，可接受——索引只用于这一轮注入提示，从不参与写盘，也不会作用到档案本身。
- 加一条契约测试：任意写入口改完 `profile.md` 后，内存索引里该 id 的标签与重新解析的结果一致。漏挂入口不会报错，只会表现为「改名后匹配不上」，只能靠测试兜。

如果日后冷启动那一次扫描在 NAS 上实测明显，再把它落盘（存 `mtimeMs` 做校准）是纯追加，不影响调用方。阶段 1 不做。

---

## 3. 对话里注入什么

顺序固定，只读边表，不写入。

**为什么不是「先查关系、从关系拿到 id」。** 边表两端只有 id，没有名字。名字（称呼、昵称、简称）的唯一真相是 `profile.md`，`meta.json` 不存，边表也不存。所以「名字 → id」这一步无法绕过名称索引；而关系表只能以 id 为键查询。两个查询互相独立，谁先谁后都行，但都躲不掉。把名字抄进边表就能「从关系查名字」，代价是改名后两处不一致，这与本计划「档案是唯一真相」的前提冲突，不做。

**关系不进门禁。** 不算「A 和 B 之间没有边就不注入 B」。知识库该认得你妻子，哪怕你正在跟同事聊天。边只回答「这两个人彼此是谁」，是补充信息。谁能被注入，由「名字在库里唯一命中一个人」决定。

1. 用现有 `personLabels`（`name`、`nicknames`、`shortNames`）在**用户这一轮输入**里对名字。不对模型上一轮的回复做匹配，避免自己说出的名字滚成下一轮的注入。只在有人物（`personId` 存在）、且这一轮有文字输入时做。匹配对象是实际送进模型的那段正文（`recordPersonInput` 返回的 `visibleContent`，超长时已截断），不是原始全文：避免给模型一张它根本看不到的名字卡片。
2. 排除当前正在聊的这个人。剩下的命中：
   - 零个：什么都不加。后缀与现在一致。
   - 多于一个人物：不注入卡片，也不弹选择。「你指的是哪一个」放到阶段 2 连同交互一起做，阶段 1 不新增下行事件类型。
   - 恰好一个人物 B：注入 B 的短卡片，再查边。
3. 短卡片最多四行：B 的名字、B 的 `relation`（相对你，可空）、一句 note 若有、以及边。不包含 B 的档案正文、简报、原文。短卡片用的是匹配时已经读到的字段，不额外读 B 的 `digest.md`、`entries.jsonl`。要看 B 的正文是阶段 2 工具的事。
4. 边的取法：**阶段 1 只取「当前人 A — B」这一条。** 不注入 B 的其它边。理由：多注一条就多一个隐私面（跟 A 聊天时把「B 和 C 是伴侣」送进这一轮），而且注入内容随全局数据变化、验收不可预测。B 的其它边留到阶段 2，连同「按需取资料」一起。求值：只查 `links.json` 一次，按 `(min(A,B), max(A,B))` 取一行；没有就是没有，短卡片照常注入。

匹配细节（不定清楚会写出误伤）：

- 判定是「标签整体作为子串出现在这一轮输入里」，不按词切分。中文没有空格，用词边界反而漏。
- 长度小于 2 个字符的标签不参与匹配。一个人如果叫「我」或单姓「王」，否则每句话都命中。
- 重名已被 `assertNamesFree` 拦住（`createPerson` 与 `updatePersonMeta` 都经它，确实比较的是 `personLabels(next)`，覆盖称呼、昵称、简称三个字段，已核对）。但 `createPerson` 只校验传入的那一个称呼，且档案里可以出现别处没有的标签：**全库唯一只在写入路径上保证，不能当不变式依赖**。所以同一句话命中两个人时，一律按下面的顺序消歧，不假设「不可能」：
  1. 命中标签完整相等（比如某人昵称就是另一个人的称呼）→ 取与当前人有边的那个人。
  2. 仍并列 → 不注入。本轮的匹配结果同时写一条 `debug` 日志（命中的 id 与标签），排障时有迹可循，但不上 UI。
- 命中当前人自己时直接丢掉，不算多命中。

这一轮不再 `listPeople`，也不逐人读档案：标签从第 2 节的内存索引取，边只查 `links.json` 一次。

拼好的文本由 `chat-handler.ts` 传入 `buildPersonContextSuffix` 的新参数（例如 `mentionedLines: string[]`）。`context.ts` 不读磁盘。放在档案正文和当前判断之后。没有命中时参数为空，后缀与现在一致。

示例：跟小 A 聊天，用户说「要不要跟小 B 说」。小 B 对上唯一档案，且 A、B 之间有边。

```text
这句话提到的人（没有对方档案正文）：
- 小 B。和你的关系：设计师同事。
- 小 B 与当前人（小 A）：同事。最近一起做项目。
```

第二行来自边表，主语明确写成「当前人（小 A）」，避免模型读成「用户和小 B」。没有边时只有第一行，第三行不存在。

整理用的 `buildOrganizeMaterials` 不加这段，避免整理把关系写进档案。自动整理不写 `links.json`。

---

## 4. 人物页

`GET /api/people/:id` 增加 `links`：任一端等于这个 id 的边，每条带另一端的 `personId` 和 `name`（读不到名字就空字符串，不因此失败）。响应形状保持现在的外层：`{ person, organizing, links }`，每条 `{ id, personId, name, relationType, note }`。页面上限 8 条，多的不展开，文案写「只显示直接关系」。不展开二度。

阅读态在「编辑」按钮之下、「资料」卡之上。有边才显示。每行「名字 · 类型」，有 note 再加一行。

编辑：类型用上面七个词，不要自由输入。对方从已有人物列表选，不能选自己。保存、修改、删除都打到边表，不打进 `meta.json`。同一对人物已有边时，保存是更新那一行，不是再插一行。

Web 人物页同样一块列表，同样的增删改。不做图。

---

## 5. 谁可以写边

| 通道 | 行为 |
|---|---|
| 人物页关系区 | 添加、改类型、改 note、删除。写 `links.json` |
| 人物对话、自动整理、点「整理」 | 不写边表。提到人名只触发第 3 节的读取 |
| `fs.watch(people/)` | 只失效内存标签索引，不碰 `links.json` |

不设 `confirmed`。能出现在表里的边都是人手动加的，都可以注入。

---

## 6. 阶段 1 开工顺序

1. **边表与名单索引。** 新增 `server/src/people/links.ts`：读、规范化、按人物查询、按两端 upsert、按 id 删除、删人时清边。单测：顺序交换后仍是一行、自指丢弃、非法类型丢弃、同对覆盖、80 字截断、300 条上限、缺文件当作空表。新增 `server/src/people/labels.ts`（纯内存索引，不落盘）：`getLabelIndex()`、`refreshLabel(id)`、构建失败后本轮跳过。单测：冷启动构建一次后第二轮不再 `readdir`；改名后立刻反映；模型用 `write`/`edit` 直接改 `profile.md` 后立刻反映；删人后不再命中；构建失败时返回空而不回落全量扫；**契约测试**——四个写入口任意一个改完档案后，索引与重新解析结果一致（漏挂入口只能靠这条测出来）。
2. **API。** `GET /api/people/:id` 的响应加一个 `links`，外层保持 `{ ...record, person, organizing }` 不动。新增 `/api/people/:id/links`：`PUT` 表示「当前人与 body.personId 的那一条」，body 含 `relationType`、`note`；`DELETE` 同一路径，body 或 query 带对方 `personId`。路由要单独加一条 `^\/api\/people\/([A-Za-z0-9]+)\/links$`，现有的 `personMatch` 只认不带后缀的。列表接口不带边。`deletePerson` 清边。不存在的对方 id 返回 400。
3. **注入。** `chat-handler.ts` 从内存标签索引取标签，按第 3 节组 `mentionedLines`。`buildPersonContextSuffix` 只负责拼进后缀。测试：未点名时后缀与现在一致；点名且唯一命中才出现短卡片；无边时仍有短卡片、没有关系行；同名两人命中时不注入并有 debug 日志；命中当前人自己时不注入；单字标签不参与匹配；整理分支不出现这段；一轮内没有 `readdir(people)`、没有逐人 `readPerson`（用 spy 断言）。
4. **移动端。** `person_page.dart` 增加「直接关系」卡和编辑。选项列表用一次 `GET /api/people` 拿到的名字，要排除当前人自己。保存、删除走 `/links` 接口，不走档案 PATCH。档案 PATCH 不改，`links` 也不进档案表单。
5. **Web。** `people.js` 同样一块列表和表单，同样走 `/links`。
6. **文档。** 本文件状态改为「阶段 1 已落地」。`architecture.md` 人物目录补 `people/links.json`。`plan_people_reply.md` 文首加一句「跨人关系见 plan_people_links.md」，不改它已落地的章节。

验收：

- 在小 A 的页面添加「同事，小 B，最近一起做项目」后，打开小 B 能看到同一行，改 note 后再打开小 A，note 已变。`links.json` 里只有一行，两个 `meta.json` 都没有 `links` 字段。
- 跟小 A 聊天并在输入里写小 B 的名字或昵称，后缀里有小 B 的短卡片；边存在时还有 A—B 那一行。输入里不提别人时，后缀与现在一致。
- 删掉小 B 后，`links.json` 不再有小 B，标签索引也不再有小 B，小 A 的关系卡不出现空白名字。
- 第二轮及以后的人物对话没有 `readdir(people)`、没有逐人 `readPerson`；把某人的 `profile.md` 改名（走接口或用 `write` 工具直接改）后，下一轮就能按新名字命中。
- 追加一条原文、自动整理之后，`links.json` 不变。
- `pnpm test --run` 中 `src/people` 与人物上下文相关测试通过；移动端 `flutter analyze` 与已有 `person_page` 测试通过。

多人命中在阶段 1 只做「不注入」，不做「你指的是哪一个」的提示；那条交互连同下行事件一起放到阶段 2。

---

## 7. 阶段 2（已落地）

三块，各自独立可验证：

### 7.1 多人命中的选择条

`buildMentionLines` 不再只是「多命中就不注入」。收敛顺序是**按把握从大到小**：

| 顺序 | 判据 | 结果 |
|---|---|---|
| 1 | 只命中一个人 | 直接注入。 |
| 2 | 只有一个和当前人有边 | 认定是他。人认识的人里只有一个对得上，猜错代价最低。 |
| 3 | 命中标签长度严格最长且唯一 | 取更具体的那个：「小雨点」指的是「小雨点」那个人，不是「小雨」。 |
| 4 | 都拿不准 | **不注入**，返回 `candidates`，界面显示选择条。 |

第 3 条是后加的：称呼唯一性在写入端是硬约束（`assertNamesFree`），所以真实的
「多命中」基本只剩标签互相包含（`小雨` ⊂ `小雨点`）。这类不必打扰人。
真正需要人裁决的是「一句话里点了两个等长称呼」或「两个都有边」。

选中之后**怎么记住**：

- 会话上多一个 `focusPersonId`（`session` 元数据），不存名字，只存 id。
- 下一轮装配时按 `本轮显式传入 > 会话上记住的` 取。这句话里没写名字（「他老婆」）
  也能接上；写了名字则以名字为准，不会被上次的选择带偏。
- 只在人物会话里读写，普通聊天不碰这个字段。

协议：新增下行 `personMentionChoice`（带 `labels` 与 `candidates`），上行
`chatMessage.focusPersonId`。**没有复用它 `toolPermissionRequest`**：那个不答就不执行，
这个不答也不影响这一轮回答，混在一起界面会分不清两件事。

### 7.2 只读工具 `get_person_summary(personId)`

`server/src/people/summary.ts`。返回称呼、和我的关系、身份、与当前人的那条边、
档案正文前 400 字、以及其它关系（二度）。

- **按轮注入，不进全局注册表。** `ChatOptions.extraTools` 只在人物非整理轮传，
  用完即弃。放进全局注册表等于让普通聊天也能按 id 读任何人物档案。
- 二度关系只在这里给。首包仍然不注入——那等于把「B 和 C 是伴侣」塞进每一轮。
- 正文超 400 字时指路 `people/<id>/profile.md`，不把全文贴回来。
- 「## 基本信息」段去掉：关系、身份上面已经按语义给了，再贴一遍是同一件事两份。

### 7.3 不做的事

- 不做「二度关系图」。要看得走工具，让它在用户可见的一轮里出现。
- 不做自动写边：提到名字永远只读。
- 不改 `digest.md` / `entries.jsonl` 的格式。

### 验收

- 一句话里点两个都有边的人：出现选择条，选完之后下一轮「他老婆」能接上。
- 两个都没边、其中一个称呼更长：自动取长的那个，不弹选择条。
- 人物对话里问「他做什么工作的」，模型会调 `get_person_summary`，工具结果在消息流里可见。
- 普通聊天里没有 `get_person_summary` 这个工具。
- `pnpm test --run`、`flutter analyze`、`flutter test` 全绿。

---

## 8. 和现有代码的对应

| 现有 | 阶段 1 动哪里 | 状态 |
|---|---|---|
| 新增 `server/src/people/links.ts` | 边表的读写、规范化和查询 | 已落地 |
| 新增 `server/src/people/labels.ts` | 内存标签索引、失效重读、契约测试 | 已落地 |
| 新增 `server/src/people/mention.ts` | 这一轮点名了谁、拼要注入的那几行 | 已落地 |
| 新增 `server/src/people/profile-path.ts` | 从 `people/<id>/profile.md` 绝对路径反推 id 并刷新索引 | 已落地 |
| `server/src/people/store.ts` 各写入口 | 写完 `profile.md` 后 `refreshLabel(id)`；`deletePerson` 删项 | 已落地 |
| `server/src/tools/file-tools.ts` `write`/`edit` | 命中 `people/<id>/profile.md` 时同样 `refreshLabel` | 已落地 |
| `server/src/people/store.ts` `listPeople` | 目录名按 id 格式过滤，别把 `links.json` 当人物读 | 已落地 |
| `server/src/people/store.ts` `deletePerson`、`personLabels` | 删人时清边。匹配只用现成标签，不改标签结构 | 已落地 |
| `server/src/people/context.ts` `buildPersonContextSuffix` | 多一段「这句话提到的人」 | 已落地 |
| `server/src/server/chat-handler.ts` 人物非整理分支 | 匹配名字、查边、组文案 | 已落地 |
| `server/src/server/routes/people.ts` | 详情带边，边的写入和删除 | 已落地 |
| `server/src/people/auto-organize.ts` | 不改 | 未动 |
| `mobile/lib/ui/person_page.dart` | 直接关系卡 | 已落地 |
| `server/src/server/public/js/features/people.js` | 同上 | 已落地 |
| 新增 `server/src/people/summary.ts` | `get_person_summary`：短卡片 + 档案前 400 字 + 二度 | 阶段 2 已落地 |
| `chat/index.ts` `ChatOptions.extraTools` | 按轮注入工具，不进全局注册表 | 阶段 2 已落地 |
| `session.focusPersonId` | 「提到的人」选定记在会话上 | 阶段 2 已落地 |
| `protocol.ts` `personMentionChoice` | 多命中候选下行事件 | 阶段 2 已落地 |
| 新增 `public/js/features/mention-choice.js` | Web 候选条 | 阶段 2 已落地 |
| `mobile/lib/ui/chat_page.dart` `_MentionChoiceBar` | App 候选条 | 阶段 2 已落地 |
| `meta.json`、`profile.md`「基本信息」 | 不改语义，不增加 `links` 字段 | 已核对 |

实现上的两处偏差，记在这里免得以后按原文对不上：

1. **超限不截断读入。** 原文写「全表最多 300 条，超出拒绝这次写入，不要静默截断」。
   落地时读入路径不做裁剪（裁剪等于静默删数据），只在 `upsertLink` 新增时拒绝。
2. **`fs.watch(people/)` 的测试只断言降级。** `fs.watch` 递归在沙箱里会 `EMFILE`，
   事件时序也不可依赖。watcher 本就是最后一层兜底，正确性由四个写入口的
   `refreshLabel` 保证，所以测试断言的是「watcher 不可用时匹配仍然正确」。`
