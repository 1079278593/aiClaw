# aiClaw - 个人本地知识库AI助手

## 项目信息
- **平台**：开发机是 macOS，路径用正斜杠。服务端文档里出现的 Windows 路径是历史遗留，以仓库实际结构为准。
- 启动服务器：在 `server/` 执行 `pnpm build && node dist/cli/index.js start`
- 运行测试：在 `server/` 执行 `pnpm test --run`

## 移动端验证约定（务必遵守）

- **禁止在 iOS 模拟器上运行或调试**。验证改动只用：`flutter analyze`、`flutter test`、`flutter build ios --no-codesign`（只验证编译，不启动），以及真机。
- **iOS 发包必须走 fir**，见 `mobile/docs/release_fir.md`；不要让用户手动拖 IPA。
- **Android 完全不管**：不编译、不打包、不发包、不验证。`flutter build apk` 不要跑，也不要为「顺手验证一下」去装 Android SDK 或起模拟器。
- 模拟器实例由用户自己清理，不要代为删除或重建。

## 架构
项目架构、模块职责、API 路由、数据格式，参见 [server/docs/architecture.md](server/docs/architecture.md)

## 关键入口
- 配置结构与默认值：`server/src/config/schema.ts`、`server/templates/config.json`
- 数据目录路径与初始化：`server/src/config/paths.ts`、`server/src/config/index.ts`、`server/src/config/init-strategies.ts`
- HTTP / WebSocket 服务：`server/src/server/`
- 对话与会话持久化：`server/src/chat/`、`server/src/session/`
- 前端：`server/src/server/public/`，使用原生 ES Modules，无前端构建工具。
- 移动端：`mobile/`，Flutter 客户端。实现以 `mobile/docs/` 为准。
- 测试文件通常与源码同目录，命名为 `*.test.ts`。

## 专项设计
- 语音识别（ASR）接入方案与 NAS 服务配置：`server/docs/asr_plan.md`
- Provider 配置、模型能力和 thinking 参数：`server/docs/provider_api.md`
- 对话截断、压缩、系统提示词和上下文控制：`server/docs/conversation_control_logic.md`
- 对话循环（ReAct / Function Calling）、上下文装配时序与 token 累积：`server/docs/chat_loop_and_context.md`
- 上下文治理（五格进窗口、记忆分层配额、历史里的大工具结果）：`server/docs/context_governance_plan.md`
- 人物资料只有一份（基本信息 vs 资料、单源、写入口）：`server/docs/people_profile_layers.md`
- 多会话切换与生成中状态保留：`server/docs/session_switch_flow.md`
- 初始化流程、模板与更新策略：`server/docs/init_method.md`
- Token 用量和费用统计：`server/docs/token_cost_stats.md`
- 多端鉴权 / CORS / WS 凭证：`server/docs/multi_client.md`
- 移动端连接、界面与会话运行时：`mobile/docs/client_surfaces.md`、`mobile/docs/session_runtime.md`

## 视觉设计（改界面之前必读，不是「可参考」）
**任何改颜色、字号、间距、圆角、阴影、组件长相的活儿，先读 `design/` 再动手。**
没读过就写，几乎一定是在页面里硬编码。改哪一块就读哪一篇：

- 索引：[design/README.md](design/README.md)
- [01 基础设计知识](design/01-foundations.md)：颜色、字体、间距、起步配方。**新页面 / 新组件先读这篇。**
- [02 Token 三层](design/02-tokens.md)：角色槽位表、双端策略、Android 取舍
- [03 组件](design/03-components.md)：按钮、输入、卡片、列表、弹窗、对话气泡
- [04 跨页面模式](design/04-patterns.md)：空状态、加载、错误、动效

**单一来源 `design/tokens.json`**：三套主题（`khaki` / `daylight` / `monochrome`）的颜色、
字号阶梯、间距四档、圆角四档、阴影全在这里，脚本分发到 Web 的 `tokens.css` / `product.css`
和 App 的 `mobile/lib/ui/ai_theme_colors.g.dart`（`AiRadius` / `AiSpace` / `AiFont`）。
改动对比的 `--diff-add-*` / `--diff-del-*` 也在同一份里，见 `design/03-components.md` 的「行标记」。

- 那两个落点是**生成物，不要手改**；改值只改 `design/tokens.json`，然后
  `node design/generate-tokens.mjs`（或双击 `design/生成设计令牌.command`）。
- **不写裸值**：页面里出现 `#efefef`、`fontSize: 17`、`EdgeInsets.all(13)`、`borderRadius: 10`
  就是错的，换成角色（`scheme.surface` / `AiFont.lead` / `AiSpace.snug` / `AiRadius.button`，
  Web 用 `var(--...)`）。
- 同一角色两端同值：改一处就要 Web 与 App 都改到，不要只改一端。
- 守卫测试：Web `server/src/server/public/web-tokens.test.ts`，App `mobile/test/card_row_spec_test.dart`、
  `mobile/test/design_system_test.dart`。能写成断言的统一，就补一条断言，别靠肉眼复核。
