import 'package:flutter/material.dart';
import 'package:package_info_plus/package_info_plus.dart';

import '../src/api_client.dart';
import '../src/app_controller.dart';
import 'account_settings_page.dart';
import 'ai_theme.dart';
import 'context_sources_page.dart';
import 'update_tile.dart';
import 'widgets/ai_states.dart';

class MorePage extends StatelessWidget {
  const MorePage({super.key, required this.controller});
  final AppController controller;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(toolbarHeight: 48, title: const Text('更多')),
      body: ListenableBuilder(
        listenable: controller,
        builder: (context, _) {
          return ListView(
            padding: const EdgeInsets.fromLTRB(AiSpace.s2, AiSpace.s1, AiSpace.s2, AiSpace.s3),
            children: [
              _AccountCard(controller: controller),
              const _SectionLabel('外观'),
              _AppearanceSection(controller: controller),
              const _SectionLabel('对话'),
              _CardGroup(children: [
                SwitchListTile(
                  title: const Text('展开推理与工具过程'),
                  value: controller.showProcess,
                  onChanged: controller.setShowProcess,
                ),
                SwitchListTile(
                  title: const Text('允许写入'),
                  subtitle: const Text('关闭时，写文件工具会逐次询问'),
                  value: controller.writeEnabled,
                  onChanged: controller.setWriteEnabled,
                ),
              ]),
              const _SectionLabel('服务'),
              _CardGroup(children: [
                ListTile(
                  title: const Text('服务与模型'),
                  subtitle: const Text('密钥、默认模型和 Trilium'),
                  trailing: const Icon(Icons.chevron_right, size: 18),
                  onTap: () => Navigator.of(context).push(MaterialPageRoute<void>(
                    builder: (_) => AccountSettingsPage(controller: controller),
                  )),
                ),
                ListTile(
                  title: const Text('上下文来源'),
                  subtitle: const Text('每轮对话固定带上的内容，按 token 计量，可逐块修改'),
                  trailing: const Icon(Icons.chevron_right, size: 18),
                  onTap: () => showContextSourcesPage(context, controller),
                ),
                ListTile(
                  title: const Text('用量'),
                  trailing: const Icon(Icons.chevron_right, size: 18),
                  onTap: () => Navigator.of(context).push(MaterialPageRoute<void>(
                    builder: (_) => UsagePage(controller: controller),
                  )),
                ),
              ]),
              const _SectionLabel('关于'),
              _CardGroup(children: [
                _VersionSection(controller: controller),
                UpdateTile(controller: controller),
              ]),
              const SizedBox(height: AiSpace.s3),
              // 退出是破坏性动作，单独放、用危险色，不和正常设置混在一条卡片里。
              // 现在退出只是「换一个账号」：连接页上那条记录还在，
              // 要彻底清掉令牌用账号卡片上的「移除记录」。
              OutlinedButton(
                onPressed: controller.logout,
                style: OutlinedButton.styleFrom(
                  foregroundColor: Theme.of(context).colorScheme.error,
                  side: BorderSide(color: Theme.of(context).colorScheme.error.withValues(alpha: 0.4)),
                ),
                child: const Text('切换账号'),
              ),
            ],
          );
        },
      ),
    );
  }
}

/// 分组标题。小号灰字，和下面的卡片内容拉开 8。
class _SectionLabel extends StatelessWidget {
  const _SectionLabel(this.text);
  final String text;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(AiSpace.half, AiSpace.s3, AiSpace.half, AiSpace.s1),
      child: Text(
        text,
        style: theme.textTheme.labelMedium?.copyWith(
          color: AiTokens.of(context).muted,
          letterSpacing: 0.4,
        ),
      ),
    );
  }
}

/// 把若干行装进一张白色卡片。行与行之间用最浅的分割线，卡片外不再画线。
///
/// 必须用 [Material] 而不是带背景色的 `Container`：`ListTile` 把水波纹画在
/// 最近的 Material 上，中间夹一层有底色的 `DecoratedBox` 会让涟漪看不见
/// （框架会直接抛断言）。
class _CardGroup extends StatelessWidget {
  const _CardGroup({required this.children});
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Material(
      color: scheme.surfaceContainerLow,
      borderRadius: BorderRadius.circular(AiRadius.card),
      clipBehavior: Clip.antiAlias,
      child: Column(
        children: [
          for (var i = 0; i < children.length; i += 1) ...[
            if (i > 0) Divider(height: 1, indent: AiSpace.s2, endIndent: AiSpace.s2),
            children[i],
          ],
        ],
      ),
    );
  }
}

/// 当前连接：账号 + 地址。放在最上面，是最该一眼看到的事实。
class _AccountCard extends StatelessWidget {
  const _AccountCard({required this.controller});
  final AppController controller;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final account = controller.config?.accountId ?? '';
    return Container(
      padding: const EdgeInsets.all(AiSpace.s2),
      decoration: BoxDecoration(
        color: scheme.primaryContainer,
        borderRadius: BorderRadius.circular(AiRadius.card),
      ),
      child: Row(
        children: [
          Icon(Icons.dns_outlined, size: 20, color: scheme.onPrimaryContainer),
          const SizedBox(width: AiSpace.snug),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  account.isNotEmpty ? account : '当前账号',
                  style: theme.textTheme.bodyMedium?.copyWith(
                    fontWeight: FontWeight.w600,
                    color: scheme.onPrimaryContainer,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  controller.baseUrl.isEmpty ? '未连接' : controller.baseUrl,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.labelSmall?.copyWith(
                    color: scheme.onPrimaryContainer.withValues(alpha: 0.8),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// 外观：主题、字体、字号。
///
/// 主题从「三个 RadioListTile 摊三行」收成一条横向分段：
/// 主题只有三个固定选项，横向排列能一眼看全，也省两行高度。
class _AppearanceSection extends StatelessWidget {
  const _AppearanceSection({required this.controller});
  final AppController controller;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    const themes = [('light', '卡其'), ('daylight', '明亮'), ('monochrome', '墨灰')];
    final current = themes.any((item) => item.$1 == controller.themeId)
        ? controller.themeId
        : themes.first.$1;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _CardGroup(children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(AiSpace.s2, AiSpace.s1, AiSpace.s2, AiSpace.s1),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Text('主题', style: theme.textTheme.bodyMedium),
                  ],
                ),
                const SizedBox(height: AiSpace.s1),
                SizedBox(
                  width: double.infinity,
                  child: SegmentedButton<String>(
                    segments: [
                      for (final item in themes)
                        ButtonSegment(value: item.$1, label: Text(item.$2)),
                    ],
                    selected: {current},
                    showSelectedIcon: false,
                    onSelectionChanged: (value) => controller.setTheme(value.first),
                  ),
                ),
              ],
            ),
          ),
          Divider(height: 1, indent: AiSpace.s2, endIndent: AiSpace.s2),
          SwitchListTile(
            title: const Text('衬线字体'),
            subtitle: const Text('关闭时使用系统无衬线'),
            value: controller.serif,
            onChanged: controller.setSerif,
          ),
          Divider(height: 1, indent: AiSpace.s2, endIndent: AiSpace.s2),
          // 字号原本是一个 12～22 的滑块，收成开关会丢掉中间档，所以保留滑块，
          // 只是把它放进卡片里、右侧显示当前值。
          Padding(
            padding: const EdgeInsets.fromLTRB(AiSpace.s2, AiSpace.s1, AiSpace.s2, 0),
            child: Row(
              children: [
                Text('字号', style: theme.textTheme.bodyMedium),
                const Spacer(),
                Text(
                  '${controller.fontSize.round()}',
                  style: theme.textTheme.labelMedium?.copyWith(
                    color: AiTokens.of(context).muted,
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
              ],
            ),
          ),
          Slider(
            min: 12,
            max: 22,
            divisions: 10,
            value: controller.fontSize.clamp(12, 22).toDouble(),
            label: controller.fontSize.round().toString(),
            onChanged: controller.setFontSize,
          ),
        ]),
      ],
    );
  }
}

class _VersionSection extends StatefulWidget {
  const _VersionSection({required this.controller});
  final AppController controller;

  @override
  State<_VersionSection> createState() => _VersionSectionState();
}

class _VersionSectionState extends State<_VersionSection> {
  String _app = '…';
  String _server = '…';

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    var app = '未知';
    try {
      final info = await PackageInfo.fromPlatform();
      app = '${info.version} (${info.buildNumber})';
    } catch (_) {}
    var server = '未知';
    final base = widget.controller.baseUrl;
    if (base.isNotEmpty) {
      try {
        final health = await widget.controller.api.getJson(apiUri(base, '/health'));
        final version = health['version'];
        final commit = health['commit'];
        if (version is String && version.isNotEmpty) {
          server = commit is String && commit.isNotEmpty ? '$version · $commit' : version;
        }
      } catch (_) {}
    }
    if (!mounted) return;
    setState(() {
      _app = app;
      _server = server;
    });
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    Widget line(String label, String value) => Padding(
      padding: const EdgeInsets.symmetric(horizontal: AiSpace.s2, vertical: AiSpace.s1),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 64,
            child: Text(
              label,
              style: theme.textTheme.bodySmall?.copyWith(
                color: AiTokens.of(context).muted,
              ),
            ),
          ),
          Expanded(
            child: Text(
              value,
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
                fontFeatures: const [FontFeature.tabularFigures()],
              ),
            ),
          ),
        ],
      ),
    );
    return Column(
      children: [
        line('App', _app),
        Divider(height: 1, indent: AiSpace.s2, endIndent: AiSpace.s2),
        line('服务', _server),
      ],
    );
  }
}

class UsagePage extends StatefulWidget {
  const UsagePage({super.key, required this.controller});
  final AppController controller;

  @override
  State<UsagePage> createState() => _UsagePageState();
}

class _UsagePageState extends State<UsagePage> {
  var _days = 7;
  var _tab = 0;
  String? _error;
  List<UsageDay> _daily = [];
  List<UsageStat> _stats = [];

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final daily = await widget.controller.loadUsageDaily(_days);
      final stats = await widget.controller.loadUsageStats();
      if (!mounted) return;
      setState(() {
        _daily = daily;
        _stats = stats;
        _error = null;
      });
    } on ApiException catch (error) {
      if (!mounted || error.unauthorized) return;
      setState(() => _error = error.message);
    }
  }

  Future<void> _flush() async {
    try {
      await widget.controller.flushUsage();
      await _load();
    } on ApiException catch (error) {
      if (!mounted || error.unauthorized) return;
      setState(() => _error = error.message);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    // 数字用等宽数字：一列金额对不齐是最明显的「没设计」。
    TextStyle? numStyle() => theme.textTheme.bodySmall?.copyWith(
          color: scheme.onSurfaceVariant,
          fontFeatures: const [FontFeature.tabularFigures()],
        );
    final rows = _tab == 0
        ? [
            for (final day in _daily)
              _UsageRow(
                title: day.date,
                value: '${day.totalTokens.toStringAsFixed(0)} tokens',
                trailing: day.totalCost.toStringAsFixed(4),
                valueStyle: numStyle(),
              ),
          ]
        : [
            for (final stat in _stats)
              _UsageRow(
                title: '${stat.provider} / ${stat.model}',
                value:
                    '输入 ${stat.inputTokens.toStringAsFixed(0)} · 输出 ${stat.outputTokens.toStringAsFixed(0)} · 计费 ${stat.billingOutputTokens.toStringAsFixed(0)}',
                trailing: stat.cost.toStringAsFixed(4),
                valueStyle: numStyle(),
              ),
          ];
    return Scaffold(
      appBar: AppBar(
        toolbarHeight: 48,
        title: const Text('用量'),
        actions: [
          IconButton(onPressed: _flush, icon: const Icon(Icons.refresh), tooltip: '刷新统计'),
          const SizedBox(width: AiSpace.half),
        ],
      ),
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(AiSpace.s2, AiSpace.s1, AiSpace.s2, 0),
            child: Row(
              children: [
                Expanded(
                  child: SegmentedButton<int>(
                    segments: const [
                      ButtonSegment(value: 0, label: Text('按日')),
                      ButtonSegment(value: 1, label: Text('汇总')),
                    ],
                    selected: {_tab},
                    showSelectedIcon: false,
                    onSelectionChanged: (value) => setState(() => _tab = value.first),
                  ),
                ),
                if (_tab == 0) ...[
                  const SizedBox(width: AiSpace.s2),
                  Expanded(
                    child: SegmentedButton<int>(
                      segments: const [
                        ButtonSegment(value: 7, label: Text('7 天')),
                        ButtonSegment(value: 30, label: Text('30 天')),
                      ],
                      selected: {_days},
                      showSelectedIcon: false,
                      onSelectionChanged: (value) {
                        setState(() => _days = value.first);
                        _load();
                      },
                    ),
                  ),
                ],
              ],
            ),
          ),
          if (_error != null)
            Padding(
              padding: const EdgeInsets.fromLTRB(AiSpace.s2, AiSpace.s1, AiSpace.s2, 0),
              child: Text(
                _error!,
                style: theme.textTheme.bodySmall?.copyWith(color: scheme.error),
              ),
            ),
          Expanded(
            child: rows.isEmpty
                ? AiEmptyState(
                    icon: Icons.insights_outlined,
                    title: '还没有用量',
                    // 空状态要说清「什么时候会有」，不要只说没有。
                    detail: _error == null
                        ? '发几条消息之后，这里会按天和模型列出 token 与费用。'
                        : null,
                  )
                : ListView.separated(
                    padding: const EdgeInsets.fromLTRB(
                        AiSpace.s2, AiSpace.s1, AiSpace.s2, AiSpace.s3),
                    itemCount: rows.length,
                    separatorBuilder: (_, _) => const SizedBox(height: 2),
                    itemBuilder: (context, index) => rows[index],
                  ),
          ),
        ],
      ),
    );
  }
}

/// 一行用量：左边名称 + 明细，右边一个等宽的数字。
class _UsageRow extends StatelessWidget {
  const _UsageRow({
    required this.title,
    required this.value,
    required this.trailing,
    this.valueStyle,
  });

  final String title;
  final String value;
  final String trailing;
  final TextStyle? valueStyle;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: AiSpace.snug, vertical: AiSpace.s1),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerLow,
        borderRadius: BorderRadius.circular(AiRadius.card),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.bodyMedium?.copyWith(
                    fontWeight: FontWeight.w500,
                    color: scheme.onSurface,
                  ),
                ),
                const SizedBox(height: 2),
                Text(value, maxLines: 2, style: valueStyle),
              ],
            ),
          ),
          const SizedBox(width: AiSpace.s1),
          Text(trailing, style: valueStyle),
        ],
      ),
    );
  }
}
