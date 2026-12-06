# 03 · 组件

组件是 Token 的最后一层。按钮和输入框的状态是闭合的（默认、悬停、按下、焦点、禁用、错误），直接写死，不用等「出现三次再抽」。那条是编程里避免过早抽象的经验，用在这里会让人不知道该何时补状态。

卡片、列表、弹窗没有这套交互状态，只规定结构和间距。

两端已经有对应物，不要另起一套名字：

| 组件 | Web | Flutter |
| --- | --- | --- |
| 按钮 | `<button>`，主操作用强调色 | `FilledButton` / `TextButton` |
| 输入 | `input` / `textarea` | `TextField` |
| 卡片 | 白底区块 | `Card` 或自绘容器 |
| 列表 | 行 + 间距 | `ListTile` |
| 弹窗 | 居中浮层 | `AlertDialog` |
| 轻提示 | 行内错误文案 | `SnackBar` |

颜色一律走 [02 的角色槽位](02-tokens.md)，不写死色号。

## 按钮

一个屏幕只有一个主按钮。

| 变体 | 何时用 | 背景 | 文字 | 圆角 |
| --- | --- | --- | --- | --- |
| 主按钮 | 这一屏唯一的提交、发送、确认 | `action-primary` | `on-action` | 8～10 |
| 次按钮 | 取消、返回、次要动作 | 透明，描边 `border-strong` | `text-primary` | 8～10 |
| 文字按钮 | 行内操作、「更多」 | 透明 | `action-primary` | 8 |

状态（三种变体共用同一套列；危险按钮另表）：

| 状态 | 主按钮 | 次按钮 | 文字按钮 |
| --- | --- | --- | --- |
| 默认 | 底 `action-primary`，字 `on-action` | 透明底，描边 `border-strong`，字 `text-primary` | 透明底，字 `action-primary` |
| 悬停 | 底 `action-primary-hover`（比主色深一档） | 底 `bg-subtle` | 底 `action-soft` |
| 按下 | 与悬停相同 | 与悬停相同 | 与悬停相同 |
| 焦点 | 不改填充，加 3px 主色 20% 的描边环 | 同左 | 同左 |
| 禁用 | 底 `bg-subtle`，字 `text-disabled`，不可点 | 描边 `border`，字 `text-disabled` | 字 `text-disabled` |
| 加载中 | 保持主按钮底色，文字换成 16px 细圈，不可再点 | 同左 | 同左 |

触屏没有悬停。Flutter 上「按下」用主色深一档即可，不必再做一档。

危险按钮（删除）单独一套，不占用主按钮名额：默认底 `danger`、字 `on-action`；悬停/按下用更深的红；禁用与上表相同。删除必须再经一次弹窗确认。

规则：

- 主按钮文案用动词（发送、保存、建立），不用「确定」包办所有事。
- Web 上主按钮的悬停色已经有 `--accent-hover`，禁用色有 `--send-btn-disabled-bg` / `--send-btn-disabled-text`。新代码沿用这两处，不要再发明 `button-bg-hover`。

## 输入框

| 状态 | 边框 | 背景 | 说明文字 |
| --- | --- | --- | --- |
| 默认 | `border-strong` | `bg-card` | 无 |
| 悬停 | `border-strong` | `bg-card` | 无。边框不必为悬停再深一档 |
| 焦点 | `action-primary` | `bg-card` | 无 |
| 错误 | `danger` | `bg-card` | 字段下方 13～14 号字，颜色 `danger` |
| 禁用 | `border` | `bg-subtle` | 无，文字用 `text-disabled` |

错误用边框和一句说明表达，背景保持 `bg-card`。整块铺 `danger-soft` 只留给横幅式错误（见 [04](04-patterns.md)），不要每个输入框都变成红底。

标签和输入框间距 8。占位文字用 `text-muted`，不要把占位文字当标签——标签始终可见。

## 输入框上方的工具条：三种聊天页共用一行

聊天页、人物-对话、心得对话的输入框上方只放**同一行**工具条
（落点 `mobile/lib/ui/chat_page.dart` 的 `_composerToolBar`）：

- 右边固定五个：模型 `tune`、领域 `bookmarks_outlined`（带数量角标）、
  附图片 `photo_library_outlined`、压缩 `compress`、附带当前文档 `attach_file`。
  顺序、图标、44×36 的触摸盒、3 的间隔三处一致，不要各写一套。
- 左边只有人物-对话多一个紧凑的「整理」文字按钮；其余两种页面左边留空，
  五个图标仍然贴右。
- 附带当前文档是**开关**：用图标亮暗（`attach_file` / `attach_file_outlined`）
  表达状态，不要塞进「⋯」菜单让人展开才知道现在开没开。
- 页面级、低频的入口（历史会话、上下文来源、待应用、图片裁剪说明之类）
  才留在顶栏；顶栏不要再重复这五个。同一排按钮在顶栏和输入框上方各出现
  一次，是这一条要禁掉的主要问题。

## 卡片

- 背景 `bg-card`，页面是 `bg-page`。层次靠这两层色差，默认不加阴影。
- 内边距 16。卡片之间的间距 ≥ 16，通常 24。
- 圆角 12～16。同一屏不要混用 8 和 16 的卡片。
- 只有真正浮在内容之上的菜单、弹层才用阴影：`0 4px 16px rgba(0,0,0,0.06)`。
- **列表里的卡片行是例外**：内边距 12、卡片间距 8（下面「两种行」一节）。
  面板级的大卡片用 16/24，一条一条的记录用 12/8——卡片内部比卡片之间松，
  才读得出「一张卡」和「一组卡」的区别。

## 列表

- 同一组内行距 12～16，或用整行点击区域代替分割线。
- 需要强分隔时用一条 `border`（`#E5E7EB` 这一档），不要每行上下都画。
- 图标和文字间距 8。图标 20 或 24，和文字视觉中线对齐。
- 选中行用 `action-soft` 浅底，文字用 `on-action-soft`。不要整行铺主色。

### 两种行，按内容密度选

| 形态 | 何时用 | 结构 |
| --- | --- | --- |
| `ListTile` 行 | 只有一行标题、没有第二层信息（弹窗里的动作菜单） | 分隔靠行距，不画线 |
| 卡片行 | 需要「头像 / 首字 + 标题 + 补充 + 摘要 + 时间」多层（人物） | 白卡 `surfaceContainerLow`，圆角 14，内边距 12 |
| 卡片行（轻量） | 标题 + 一行补充（会话、心得文件夹、心得笔记） | 同卡片行，缺哪层就不画哪层 |

**四个首页用同一套卡片**（聊天 / 人物 / 心得 / 文档，落点分别在
`session_list_page.dart`、`people_list_page.dart`、`reflection_list_rows.dart`、
`document_browser.dart`）：
页面左右 16、卡片间距 8、卡片内边距 12、圆角 14、底色 `surfaceContainerLow`、
最小高度 64。四个数字收在 `ai_theme.dart` 的 `AiCardRow` 里，页面直接引用，
不要再写一套 `fromLTRB(12, 10, 8, 10)` 之类的裸值——那正是四个列表一度
「卡片高低、留白、贴边全不一样」的原因。
一屏里出现两种形状（一部分铺在页面底色上的裸行、一部分是白卡），
读起来就是两个 App 拼在一起——这个错误发生过一次，见 `web-tokens` 那类守卫测试的思路：
能写成断言的统一，就不要靠「看着差不多」。守卫测试见
`mobile/test/card_row_spec_test.dart`。

卡片行的取舍（落点 `mobile/lib/ui/people_list_page.dart`）：

- 规格常量：`AiCardRow`（`mobile/lib/ui/ai_theme.dart`）。间距 **8**、内边距
  **12**、最小高度 **64**。内比外大一点，列表才成组。
- 名字 `titleSmall` + 600；补充（又名、副标题）`labelSmall` `onSurfaceVariant`；
  摘要 `bodySmall` `onSurfaceVariant`；时间 `labelSmall` `muted` + 等宽数字。
- 右侧的数量（心得笔记数、文档目录篇数）用 `labelSmall` `muted` + 等宽数字，
  后面才是 `chevron_right`；数量与箭头之间 2～8 的间距，别把箭头推得太远。
- 行尾那个 `PopupMenuButton` 必须压到 28×28。它的默认触摸区是 48，
  会把只有两行文字的卡片从 63 撑到 72，于是「同一屏两种卡高」——
  这个问题真的出现过（聊天卡片 72、人物卡片 63）。
- 首字头像 38 圆，底 `primaryContainer`、字 `onPrimaryContainer`。
  不要用整块主色，主色面积要压在 10% 以内。
- 图标一律线条风格（`_outlined`）：列表里同时出现实心图标和线条图标时，
  实心那块会显得比正文还重。
- 不用 [ListTile]：它的固定高度会把三行内容摊散，看起来「浪费空间」。
- 子层级（心得里的子文件夹）靠**内容左缩进**表达从属，卡片宽度不变；
  整张卡跟着缩窄会让深处的层级被挤成一条。缩进从卡片内边距之后算起，
  展开箭头放在行尾——放行首会额外占掉 20～24 宽，把图标推得比别的列表更靠右。

## 对话 cell（气泡）

三种对话页（聊天、人物-对话、心得对话）共用一份气泡，规格只有一个落点：
`mobile/lib/ui/chat_cell.dart` 的 `AiChatCell`。页面里不要再拼第二套
`Align + Container + BoxDecoration`。

- 几何：最大宽度 `0.86 ×` 屏宽、内边距 12/8、气泡间距 8、圆角 12 且
  **靠说话人那一侧的角收小到 4**（朝向靠角表达，不靠颜色）；
- 颜色：自己 `primaryContainer`、对方 `surfaceContainerLow` + 一圈 `outlineVariant`；
- 正文行高 1.55（`AiChatCell.textHeight`）。

气泡里**可以有动作**，但只有一个槽位 `trailing`，排在正文与过程之后、靠左：

| 情况 | 动作 | 写法 |
| --- | --- | --- |
| 一轮回答提出了知识区改动 | 「应用」 | `AiChatCell.action(...)`，tonal 按钮、高 32 |
| 什么下一步都没有 | 不放 | —— |

规则：

- 动作是**这一轮回答**的收尾，不是整页导航。所以「应用」放在气泡里，
  而不是只留一个右上角的入口；右上角那个仍然保留，作为全局待应用列表。
- 一屏里可能有多条回答各带一个「应用」，因此用 tonal 而不是主色按钮：
  主色一屏只该有一个（design/03 按钮一节）。
- 状态（等待生成 / 正在识别 / 识别失败）也走气泡，不要浮在页面别处：
  页级 loading 只能在别处闪一下，识别完消息会「跳」出来。

### 两种「还没有正文」的气泡

| 状态 | 气泡里画什么 |
| --- | --- |
| 语音已发出、等识别 | `TranscribingPlaceholder('正在识别')` |
| 已 `chatStart`、第一个 chunk 还没到 | `TranscribingPlaceholder('正在生成')` |

两者都必须占住真实的消息位置。「空气泡不画」的规则（生成被取消、只有工具
调用的历史消息）要显式放过这两种，否则用户发完话屏幕上什么都没有——看起来
就是没反应。

## 选择器：左右分栏，不要上下堆叠

选「提供商 → 模型 → 参数」这类有从属关系的三级值，用左右分栏
（落点 `mobile/lib/ui/chat_page.dart` 的 `_ModelSheet`）：

- 左栏固定宽 96，放第一层（提供商），选中用整行浅底、**不画勾**；
- 右栏占剩余宽度，上半是第二层（模型，行尾画勾 + 「看图」小角标），
  下半是第三层（参数，用一排小胶囊 `Wrap`，不画勾只换底色）；
- 弹层高度按屏高定（`0.72 ×` 屏高，夹在 280～520），**不要**用
  `IntrinsicHeight` 去量懒加载列表——它会直接抛
  `RenderShrinkWrappingViewport does not support returning intrinsic dimensions`。
  固定高度 + 两栏各自滚动，模型多时也只是列表内滚。

上下三段堆叠的问题是：三层长得一样、各带分隔线，选的时候得先判断
「现在看的是第几层」，而且第三层离第一层隔了一屏，看不出它属于谁。

### 页签不做「必须选一个」

`SegmentedButton` 默认要求永远有一项选中。当这组页签可能**整组不适用**时
（人物抽屉：停在「对话」页时，档案 / 摘要 / 原文三页一个都不是当前页），
必须 `emptySelectionAllowed: true` 并在不适用时传空集：

```dart
selected: views.contains(current) ? {current} : const <String>{},
emptySelectionAllowed: true,
onSelectionChanged: (picked) {
  if (picked.isEmpty) return;   // 空集是 M3 的取消动作，不该当成切页
  onPick(picked.first);
},
```

反例：把不适用的情况回退成 `keys.first`。界面会一直亮着第一项，用户点了
「对话」却看不出切换发生了——它在用一个高亮撒谎。

## 文档与文本：行标记（diff / 高亮复用同一套几何）

大段原文（提交前的改动、搜索结果、批注）都用**单栏行列表**，不要并排两栏。
两栏在窄屏上每行只剩十来个字、换行位置还不同，眼睛要在两栏之间找对应行——
「几乎没法认真对比」。

| 元素 | 规格 |
| --- | --- |
| 行 | `display:flex`，行号 26 宽、右对齐、`muted`、等宽数字，正文等宽字体 |
| 行内边距 | 上下 8（`--space-1`），右侧 16，左侧留出 3 宽的竖线槽 |
| 行高 | 1.6 |
| 改动行 | 左侧 3 宽竖线 + 本色浅底；新增 `--diff-add-line`/`--diff-add-bg`/`--diff-add-text`，删除换 `del` 一组 |
| 未改动 | 无底、无竖线，字色 `text2` |
| 折叠 | 连续未改动超过 3 行时，折成一行「⋯ 未改动 N 行」，首尾各留一行上下文 |
| 统计 | 顶部 `+N −M 行`，等宽数字；增删各自用自己那套字色 |
| 图例 | 底部两个 10×10 色块 + 文字，说明哪色代表什么 |
| 不变区 | 对比之外、但应用后仍然存在的一段（如 front matter）：灰底、无增删色、上方一句「……· 应用后不变」 |

**不变区必须显式写出来。** 直觉做法是「只是对比正文，其他不用管」，但对比里缺了
front matter，用户看到的就是「这些行被删了」——他明明只想在开头加一行。反过来把它
塞进 diff 又会变成「未改动 6 行」，读起来是噪音。所以单独一块，并把话说全：
「标题与时间戳 · 应用后不变」。落点 `AiDiffFixedBlock`、`ai_diff_view.dart`。

成因记在这里，免得再犯：reflection 的 `base.md` 存的是**目标文件原文**（含 front matter），
`proposed.md` 只存正文（front matter 在 apply 时按 `meta.fields` 重新拼）。两边口径不同，
直接 diff 就会把标题和时间戳标成删除。`readPendingDetail` 现在统一剥成正文返回，
front matter 走单独的 `frontMatter` 字段。守卫测试 `server/src/pending/detail-scope.test.ts`。

三条硬规则：

1. **只做到行级。** 不做词级/字符级高亮——中文没有空格分词，字符级在整行
   几乎全变时会糊成一片色块，反而更难读。行级已经能让人一眼看出「哪几行动了」。
2. **颜色只认 `--diff-*`。** 六个别名（`add/del` × `bg/line/text`）在 `tokens.json`
   里三套主题各定义一份，与其他颜色一起分发。不要在页面里挑 `--success` 拼一个出来。
3. **行标记与「文档高亮」是两件事，共用几何。** 行标记 = 结构化对比（谁比谁多了
   哪几行，有增删语义）；文档高亮 = 单篇文本上的标注（搜索命中、批注、待办）。
   后者将来复用 `.pending-diff-line` 的间距/行号/竖线槽，换一套颜色变量即可，
   不要重新发明 padding 与 border-left。

落点：
- App `mobile/lib/ui/widgets/ai_diff_view.dart`、算法 `mobile/lib/src/text_diff.dart`
- Web `server/src/server/public/js/diff-lines.js`、样式 `styles/shell.css` 的 `.pending-diff-*`
- 守卫测试：`mobile/test/ai_diff_view_test.dart`、`mobile/test/text_diff_test.dart`、
  `server/src/server/public/diff-lines.test.ts`、`web-tokens.test.ts`（增删配色对比度 ≥ 4.5:1）

## 弹窗与轻提示
| 情况 | 用什么 | 不用什么 |
| --- | --- | --- |
| 需要用户做选择（删除、重命名） | 弹窗，圆角 16～20，最多两个按钮：次按钮在左，主按钮在右 | 用主色同时放两个按钮 |
| 操作结果、失败原因 | 轻提示一行字，自动消失 | 弹窗只为说「成功了」 |
| 表单校验 | 输入框就地标红 + 一句说明 | 弹窗报「请填写内容」 |

弹窗标题说清后果（「删除这条心得？」），正文补不可恢复之类的事实，按钮写「删除」而不是「是」。
