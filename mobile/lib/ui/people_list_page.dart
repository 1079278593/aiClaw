import 'package:flutter/material.dart';

import '../src/api_client.dart';
import '../src/app_controller.dart';
import '../src/reflection_groups.dart';
import 'ai_theme.dart';
import 'person_page.dart';
import 'widgets/ai_states.dart';

/// 人物首页（手机端整页 / 平板左栏的一个人物列表）。
///
/// 视觉上只做三件事，和 design/01 的起步配方对齐：
/// 1. 一层底色（`surface`）+ 白色卡片（`surfaceContainerLow`），层次靠色差，
///    不靠阴影和分割线；
/// 2. 名字是唯一的「重」元素，摘要退成次要灰，时间是辅助灰（三级文字）；
/// 3. 间距走 8 点网格，卡片内边距 12、卡片间距 8——外部比内部紧一点点，
///    列表读起来才成组。
class PeopleListPage extends StatefulWidget {
  const PeopleListPage({
    super.key,
    required this.controller,
    this.sort = 'recent',
    this.initialPane = PersonPane.profile,
    this.embedded = false,
    this.onOpen,
  });

  final AppController controller;
  final String sort;
  final PersonPane initialPane;
  final bool embedded;
  final ValueChanged<PersonSummary>? onOpen;

  @override
  State<PeopleListPage> createState() => _PeopleListPageState();
}

class PersonSummary {
  PersonSummary.fromJson(Map<String, Object?> json)
      : id = '${json['id'] ?? ''}',
        name = '${json['name'] ?? ''}',
        preview = '${json['preview'] ?? '空'}',
        updatedAt = '${json['updatedAt'] ?? ''}',
        nicknames = [
          for (final item in json['nicknames'] is List ? json['nicknames'] as List : const [])
            if (item is String && item.trim().isNotEmpty) item.trim(),
        ];

  final String id;
  final String name;
  final String preview;
  final String updatedAt;

  /// 别称。列表里用它区分同名的人，也顺带告诉用户「这个人还叫这些」。
  final List<String> nicknames;

  /// 卡片上第二行的称呼补充：有别称就拼成「又名 A、B」，没有就空。
  String get aliases => nicknames.isEmpty ? '' : '又名 ${nicknames.join('、')}';
}

class _PeopleListPageState extends State<PeopleListPage> {
  var _people = <PersonSummary>[];
  String? _error;
  var _loading = true;
  late String _sort;

  @override
  void initState() {
    super.initState();
    _sort = widget.sort;
    if (widget.controller.baseUrl.isEmpty) {
      _loading = false;
      _error = '未连接';
      return;
    }
    _load();
  }

  @override
  void didUpdateWidget(PeopleListPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.sort != widget.sort) {
      _sort = widget.sort;
      _load();
    }
  }

  Future<void> _load() async {
    try {
      final payload = await widget.controller.api.getJson(
        apiUri(widget.controller.baseUrl, '/api/people', {'sort': _sort}),
        token: widget.controller.token,
      );
      final raw = payload['people'];
      final people = [
        for (final item in raw is List ? raw : const [])
          if (item is Map) PersonSummary.fromJson(Map<String, Object?>.from(item)),
      ];
      if (!mounted) return;
      setState(() { _people = people; _error = null; _loading = false; });
    } on ApiException catch (error) {
      if (!mounted) return;
      setState(() { _error = error.message; _loading = false; });
    }
  }

  Future<void> _create() async {
    final created = await showDialog<String>(
      context: context,
      builder: (context) => const _NameDialog(),
    );
    if (created == null || created.trim().isEmpty || !mounted) return;
    try {
      final payload = await widget.controller.api.sendJson(
        'POST',
        apiUri(widget.controller.baseUrl, '/api/people'),
        token: widget.controller.token,
        body: {'name': created.trim()},
      );
      final person = payload['person'];
      if (person is! Map) return;
      final summary = PersonSummary.fromJson(Map<String, Object?>.from(person));
      if (!mounted) return;
      _open(summary);
      await _load();
    } on ApiException catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(error.message)));
    }
  }

  void _open(PersonSummary person) {
    final open = widget.onOpen;
    if (open != null) {
      open(person);
      return;
    }
    Navigator.of(context).push(MaterialPageRoute<void>(
      builder: (_) => PersonPage(
        controller: widget.controller,
        personId: person.id,
        initialName: person.name,
        // 打开人物页默认停在档案：它是整理后的结论，比原文更有用。
        // 按名字排序时也不例外，保持「进去先看档案」这一条规则。
        initialPane: widget.initialPane,
      ),
    )).then((_) => _load());
  }

  /// 长按一张卡片：改名 / 删除。
  ///
  /// 这两个动作原先只在人物页里，而且是「点标题改名」这种没提示的隐式入口，
  /// 列表上完全没有。要在列表里收拾一个人，只能先进去、再猜哪里能点。
  /// 现在长按就和心得、会话列表保持一致：底部弹层列出动作，当前那个名字
  /// 先填进输入框，改完点保存。
  Future<void> _cardMenu(PersonSummary person) async {
    final action = await showModalBottomSheet<String>(
      context: context,
      builder: (context) {
        final scheme = Theme.of(context).colorScheme;
        return SafeArea(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(AiSpace.s2, AiSpace.s2, AiSpace.s2, AiSpace.s1),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(
                        person.name.isEmpty ? '未命名' : person.name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: Theme.of(context).textTheme.titleSmall,
                      ),
                    ),
                  ],
                ),
              ),
              ListTile(
                leading: const Icon(Icons.drive_file_rename_outline),
                title: const Text('重命名'),
                onTap: () => Navigator.pop(context, 'rename'),
              ),
              ListTile(
                leading: Icon(Icons.delete_outline, color: scheme.error),
                title: Text('删除', style: TextStyle(color: scheme.error)),
                onTap: () => Navigator.pop(context, 'delete'),
              ),
            ],
          ),
        );
      },
    );
    if (action == null || !mounted) return;
    if (action == 'rename') await _rename(person);
    if (action == 'delete') await _delete(person);
  }

  Future<void> _rename(PersonSummary person) async {
    final next = await showDialog<String>(
      context: context,
      builder: (context) => _NameDialog(
        title: '重命名',
        initial: person.name,
        action: '保存',
      ),
    );
    if (next == null || next.trim().isEmpty || !mounted) return;
    // 没改就不发请求：PATCH 一次会顺手改写 profile.md 里的称呼行。
    if (next.trim() == person.name) return;
    try {
      await widget.controller.api.sendJson(
        'PATCH',
        apiUri(widget.controller.baseUrl, '/api/people/${person.id}'),
        token: widget.controller.token,
        body: {'name': next.trim()},
      );
      await _load();
    } on ApiException catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(error.message)));
    }
  }

  Future<void> _delete(PersonSummary person) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text('删除「${person.name.isEmpty ? '未命名' : person.name}」？'),
        content: const Text('原文、摘要、档案和对话会一起删掉，不能恢复。'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('取消')),
          TextButton(
            onPressed: () => Navigator.pop(context, true),
            child: Text('删除', style: TextStyle(color: Theme.of(context).colorScheme.error)),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    try {
      await widget.controller.api.sendJson(
        'DELETE',
        apiUri(widget.controller.baseUrl, '/api/people/${person.id}'),
        token: widget.controller.token,
      );
      await _load();
    } on ApiException catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(error.message)));
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    // 手机端和底部导航的「人物」说的是同一件事，顶栏不再写一遍「人物」——
    // 那只是白占一行、把列表往下压。
    //
    // 这一行现在从**左到右**是：标题「人物」 → 剩余空间 → 排序 → 新建。
    // 以前左边只有排序按钮（「最近」），右侧孤零零一个加号，看起来像
    // 「左边是筛选、右边是唯一的动作」，而这两个其实都是这一页的动作。
    // 现在左边补上页面标题，和其它几个首页（会话 / 心得 / 文档）一致：
    // 都是「左边说这是哪一页，右边放这一页能做的事」。
    final bar = Row(
      children: [
        // 平板左栏已经有「文档 / 人物 / 心得」页签，再写一遍标题是重复的；
        // 只有手机整页需要这行标题。
        if (!widget.embedded)
          Padding(
            padding: const EdgeInsets.only(left: AiSpace.s2),
            child: Text('人物', style: theme.textTheme.titleMedium),
          ),
        const Spacer(),
        _sortButton(theme),
        IconButton(
          onPressed: _create,
          tooltip: '新建人物',
          icon: const Icon(Icons.person_add_alt),
        ),
        const SizedBox(width: 4),
      ],
    );
    if (widget.embedded) {
      return Material(
        // 嵌入式时外面可能没有 Scaffold（平板左栏直接塞进 Row），
        // 而 PopupMenuButton 的水波需要一个 Material 祖先。
        type: MaterialType.transparency,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            SizedBox(height: 48, child: bar),
            Expanded(child: _body(theme)),
          ],
        ),
      );
    }
    return Scaffold(
      body: SafeArea(
        bottom: false,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            SizedBox(height: 48, child: bar),
            Expanded(child: _body(theme)),
          ],
        ),
      ),
    );
  }

  Widget _body(ThemeData theme) {
    if (_loading) {
      // 整页第一次出现用骨架，形状贴近最终的卡片，比一个居中的圈更少跳眼。
      return const _SkeletonList();
    }
    if (_error != null) {
      // 能重试就明说重试，不要把状态码原文丢给用户（design/04 错误一节）。
      return AiErrorState(
        title: '没能读到人物',
        message: '$_error\n下拉可以重试',
        onRetry: _load,
      );
    }
    if (_people.isEmpty) {
      return AiScrollableState(
        onRefresh: _load,
        child: const AiEmptyState(
          icon: Icons.people_outline,
          title: '还没有人',
          detail: '在右上角新建一个人，把你们之间说过的话记下来。',
        ),
      );
    }
    return RefreshIndicator(
      onRefresh: _load,
      child: ListView.separated(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: AiCardRow.listPadding,
        itemCount: _people.length,
        separatorBuilder: (_, _) => const SizedBox(height: AiCardRow.gap),
        itemBuilder: (context, index) {
          final person = _people[index];
          return _PersonCard(
            person: person,
            onTap: () => _open(person),
            onLongPress: () => _cardMenu(person),
          );
        },
      ),
    );
  }

  Widget _sortButton(ThemeData theme) {
    // 排序用一个带对勾的菜单，而不是「点一下换一个词」的按钮。
    // 按钮上写「最近」时，用户分不清这是当前状态还是「点了会变最近」；
    // 两个选项都列出来、当前那个打勾，就不会读反。
    final byName = _sort == 'name';
    return PopupMenuButton<String>(
      tooltip: '排序',
      initialValue: _sort,
      onSelected: (value) {
        if (value == _sort) return;
        setState(() => _sort = value);
        _load();
      },
      itemBuilder: (context) => [
        for (final option in const [('recent', '最近'), ('name', '按称呼')])
          PopupMenuItem<String>(
            value: option.$1,
            child: Row(
              children: [
                Icon(
                  option.$1 == _sort ? Icons.check : null,
                  size: 18,
                  color: theme.colorScheme.primary,
                ),
                const SizedBox(width: AiSpace.s1),
                Text(option.$2),
              ],
            ),
          ),
      ],
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              byName ? Icons.sort_by_alpha : Icons.schedule,
              size: 18,
              color: theme.colorScheme.onSurfaceVariant,
            ),
            const SizedBox(width: 4),
            Text(
              byName ? '按称呼' : '最近',
              style: Theme.of(context).textTheme.labelMedium?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// 一个人 = 一张卡片。
///
/// 不用 [ListTile]：它的固定高度和 16 左右的内边距在「名字 + 一句摘要 + 时间」
/// 三行内容上会显得又空又散。这里自己排版，行距按字号收紧。
class _PersonCard extends StatelessWidget {
  const _PersonCard({
    required this.person,
    required this.onTap,
    this.onLongPress,
  });

  final PersonSummary person;
  final VoidCallback onTap;
  final VoidCallback? onLongPress;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final tokens = AiTokens.of(context);
    final when = reflectionRowTimeLabel(
      person.updatedAt.isEmpty ? null : person.updatedAt,
      DateTime.now(),
    );
    final preview = person.preview.replaceAll(RegExp(r'\s+'), ' ').trim();
    final aliases = person.aliases;
    return Material(
      color: scheme.surfaceContainerLow,
      borderRadius: BorderRadius.circular(AiRadius.card),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        onLongPress: onLongPress,
        child: AiCardRow.frame(
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _Avatar(name: person.name),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            person.name.isEmpty ? '未命名' : person.name,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: theme.textTheme.titleSmall?.copyWith(
                              fontWeight: FontWeight.w600,
                              color: scheme.onSurface,
                              height: 1.3,
                            ),
                          ),
                        ),
                        if (when.isNotEmpty) ...[
                          const SizedBox(width: 8),
                          Text(
                            when,
                            style: theme.textTheme.labelSmall?.copyWith(
                              color: tokens.muted,
                              fontFeatures: const [FontFeature.tabularFigures()],
                            ),
                          ),
                        ],
                      ],
                    ),
                    if (aliases.isNotEmpty) ...[
                      const SizedBox(height: 2),
                      Text(
                        aliases,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.labelSmall?.copyWith(
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                    const SizedBox(height: 3),
                    Text(
                      preview.isEmpty ? '还没有记下什么' : preview,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.bodySmall?.copyWith(
                        // 次要文字：正文用 onSurfaceVariant，不要用 muted，
                        // 摘要还是要能读，不是纯装饰。
                        color: scheme.onSurfaceVariant,
                        height: 1.35,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 2),
              Icon(Icons.chevron_right, size: 18, color: scheme.outline),
            ],
          ),
        ),
      ),
    );
  }
}

/// 圆形首字头像。人名第一个字比一个通用小人图标更容易一眼认出。
class _Avatar extends StatelessWidget {
  const _Avatar({required this.name});

  final String name;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final trimmed = name.trim();
    // 取首个「字」（runes），避免把代理对切成半个字符。
    final initial = trimmed.isEmpty ? '?' : String.fromCharCode(trimmed.runes.first);
    return Container(
      width: 38,
      height: 38,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        // 浅主色底，不铺纯主色：主色面积要控制在 10% 以内（design/01 一·2）。
        color: scheme.primaryContainer,
        shape: BoxShape.circle,
      ),
      child: Text(
        initial,
        style: Theme.of(context).textTheme.titleMedium?.copyWith(
              fontWeight: FontWeight.w600,
              color: scheme.onPrimaryContainer,
            ),
      ),
    );
  }
}

/// 空状态 / 错误状态共用的一块：图标 + 标题 + 一句下一步（design/04 空状态三行）。
/// 加载骨架：三张和真实卡片同高的浅色块，不做旋转动画（design/04 加载一节）。
class _SkeletonList extends StatelessWidget {
  const _SkeletonList();

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    Widget bar(double width, double height) => Container(
      width: width,
      height: height,
      decoration: BoxDecoration(
        color: scheme.surfaceContainerHighest,
        // 骨架条只有 8~10 高，用 AiRadius.small(8) 会变成胶囊；这里要的是
        // 「一点点圆」的占位块，不是可交互元素，所以单独取 2。
        borderRadius: BorderRadius.circular(2),
      ),
    );
    return ListView(
      padding: AiCardRow.listPadding,
      children: [
        for (var i = 0; i < 4; i += 1)
          Padding(
            padding: const EdgeInsets.only(bottom: AiCardRow.gap),
            child: Container(
              padding: AiCardRow.padding,
              decoration: BoxDecoration(
                color: scheme.surfaceContainerLow,
                borderRadius: BorderRadius.circular(AiRadius.card),
              ),
              child: Row(
                children: [
                  Container(
                    width: 38,
                    height: 38,
                    decoration: BoxDecoration(
                      color: scheme.surfaceContainerHighest,
                      shape: BoxShape.circle,
                    ),
                  ),
                  const SizedBox(width: 12),
                  Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      bar(88, 14),
                      const SizedBox(height: 8),
                      bar(180, 10),
                    ],
                  ),
                ],
              ),
            ),
          ),
      ],
    );
  }
}

class _NameDialog extends StatefulWidget {
  const _NameDialog({this.title = '新建', this.initial = '', this.action = '建立'});

  final String title;
  final String initial;
  final String action;

  @override
  State<_NameDialog> createState() => _NameDialogState();
}

class _NameDialogState extends State<_NameDialog> {
  late final _name = TextEditingController(text: widget.initial);

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text(widget.title),
      content: TextField(controller: _name, autofocus: true, decoration: const InputDecoration(labelText: '称呼')),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('取消')),
        TextButton(onPressed: () => Navigator.pop(context, _name.text), child: Text(widget.action)),
      ],
    );
  }
}
