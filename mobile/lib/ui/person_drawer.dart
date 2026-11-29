import 'dart:async';

import 'package:flutter/material.dart';

import '../src/api_client.dart';
import '../src/app_controller.dart';

/// 四块的图标与名称，只此一份。
///
/// 抽屉里的导航行、顶栏那个按钮、宽屏上的页签都读这张表：同一个页在三个地方
/// 叫同一个名字、用同一个图标，改的时候只改这里。
const _paneMeta = <String, ({IconData icon, String label})>{
  'raw': (icon: Icons.chat_bubble_outline, label: '原文'),
  'digest': (icon: Icons.summarize_outlined, label: '摘要'),
  'profile': (icon: Icons.badge_outlined, label: '档案'),
  'consult': (icon: Icons.forum_outlined, label: '对话'),
};

/// 某一页的图标。key 是 `raw` / `digest` / `profile` / `consult`。
IconData personPaneIcon(String key) => _paneMeta[key]?.icon ?? Icons.chat_bubble_outline;

/// 某一页的名称。未知 key 退回「原文」，不抛异常：这层只负责显示。
String personPaneLabel(String key) => _paneMeta[key]?.label ?? '原文';

/// 人物页右侧滑出的抽屉。
///
/// 它同时承担两件事：
/// 1. 这个人的**页面导航**（原文 / 摘要 / 档案 / 新建对话）；
/// 2. 这个人的**对话列表**（切换、改名、删除）。
///
/// 之所以把导航并进抽屉，而不是留一排页签：手机上页签行和「列表」按钮各占一行，
/// 真正的内容反而被挤下去。抽屉本来就只在一处出现，人、页、会话三件事放在一起
/// 才是一次「换个地方看」的动作，不用先在页签里选一类、再去找会话。
class PersonDrawer extends StatefulWidget {
  const PersonDrawer({
    super.key,
    required this.controller,
    required this.personId,
    required this.currentChatId,
    required this.currentPane,
    required this.onSelectPane,
    required this.onSelectChat,
    required this.onCreateChat,
    this.footer,
  });

  final AppController controller;
  final String personId;
  final String? currentChatId;
  /// 当前显示的页：`raw` / `digest` / `profile` / `consult`。
  final String currentPane;
  final ValueChanged<String> onSelectPane;
  final ValueChanged<String> onSelectChat;
  final VoidCallback onCreateChat;

  /// 列表底部的设置区（自动整理开关）。由调用方传，避免这里再读一遍人物详情。
  final Widget? footer;

  @override
  State<PersonDrawer> createState() => _PersonDrawerState();
}

class _PersonDrawerState extends State<PersonDrawer> {
  var _sessions = <SessionSummary>[];
  var _loading = true;
  String? _error;
  String? _currentId;

  @override
  void initState() {
    super.initState();
    _currentId = widget.currentChatId;
    _load();
  }

  @override
  void didUpdateWidget(PersonDrawer oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.currentChatId != widget.currentChatId) {
      _currentId = widget.currentChatId;
    }
    if (oldWidget.personId != widget.personId) {
      _load();
    }
  }

  Future<void> _load() async {
    try {
      final list = await widget.controller.personSessions(widget.personId);
      if (!mounted) return;
      // 服务端按文件先后返回，这里按最近改动从新到旧。
      list.sort((a, b) => b.updatedAt.compareTo(a.updatedAt));
      setState(() {
        _sessions = list;
        _loading = false;
        _error = null;
        if (_currentId == null || !list.any((session) => session.id == _currentId)) {
          _currentId = list.isEmpty ? null : list.first.id;
        }
      });
    } on ApiException catch (error) {
      if (!mounted) return;
      setState(() {
        _error = error.message;
        _loading = false;
      });
    }
  }

  Future<void> _rename(SessionSummary session) async {
    final input = TextEditingController(text: session.title);
    final next = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('重命名'),
        content: TextField(
          controller: input,
          autofocus: true,
          decoration: const InputDecoration(hintText: '对话名称'),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context), child: const Text('取消')),
          TextButton(
            onPressed: () => Navigator.pop(context, input.text.trim()),
            child: const Text('保存'),
          ),
        ],
      ),
    );
    input.dispose();
    if (next == null || next.isEmpty || !mounted) return;
    if (next == session.title) return;
    try {
      await widget.controller.renameSession(session.id, next);
      if (!mounted) return;
      setState(() {
        _sessions = [
          for (final item in _sessions)
            if (item.id == session.id)
              SessionSummary(id: item.id, title: next, updatedAt: item.updatedAt)
            else
              item,
        ];
      });
    } on ApiException catch (error) {
      if (!mounted) return;
      setState(() => _error = error.message);
    }
  }

  Future<void> _delete(SessionSummary session) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('删除对话'),
        content: Text('删除「${session.title.isEmpty ? '未命名' : session.title}」？只删这串对话，原文、摘要和档案都不动。'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('取消')),
          TextButton(onPressed: () => Navigator.pop(context, true), child: const Text('删除')),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    try {
      await widget.controller.deleteSession(session.id);
      if (!mounted) return;
      final rest = _sessions.where((item) => item.id != session.id).toList();
      setState(() {
        _sessions = rest;
        _error = null;
      });
      if (_currentId == session.id) {
        _currentId = rest.isEmpty ? null : rest.first.id;
        // 删掉当前的：还有别的就留在列表里继续选，删光了才通知父组件清空。
        if (rest.isEmpty) widget.onSelectChat('');
      }
    } on ApiException catch (error) {
      if (!mounted) return;
      setState(() => _error = error.message);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    // 会话标题可能在抽屉开着的时候由服务端推过来。监听 controller，
    // 这样列表里那一行会就地改成新名字，不用等人关掉抽屉再打开。
    return ListenableBuilder(
      listenable: widget.controller,
      builder: (context, _) => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 8, 4),
            child: Row(
              children: [
                Expanded(child: Text('这个人', style: theme.textTheme.titleMedium)),
                IconButton(
                  onPressed: () => Navigator.of(context).maybePop(),
                  icon: const Icon(Icons.close),
                  tooltip: '关闭',
                ),
              ],
            ),
          ),
          Expanded(
            child: ListView(
              padding: EdgeInsets.zero,
              children: [
                _paneRow('raw'),
                _paneRow('digest'),
                _paneRow('profile'),
                ListTile(
                  leading: const Icon(Icons.add),
                  title: const Text('新建对话'),
                  onTap: widget.onCreateChat,
                ),
                const Divider(),
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 8, 16, 4),
                  child: Row(
                    children: [
                      Expanded(child: Text('对话', style: theme.textTheme.labelMedium)),
                      // 这几条会话不属于任何一页，只有停在「对话」页时才有「当前」。
                      // 停在原文 / 摘要 / 档案时不标任何一条，避免两个地方同时高亮、
                      // 让人以为在看原文时也已经切到了某条对话。
                      if (widget.currentPane != 'consult' && _currentId != null)
                        Text(
                          '未选中',
                          style: theme.textTheme.labelSmall?.copyWith(
                            color: theme.colorScheme.outline,
                          ),
                        ),
                    ],
                  ),
                ),
                if (_error != null)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                    child: Text(
                      _error!,
                      style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.error),
                    ),
                  ),
                if (_loading)
                  const Padding(
                    padding: EdgeInsets.all(24),
                    child: Center(child: CircularProgressIndicator()),
                  )
                else if (_sessions.isEmpty)
                  const Padding(
                    padding: EdgeInsets.fromLTRB(16, 8, 16, 16),
                    child: Text('还没有对话'),
                  )
                else
                  for (final session in _sessions) _chatRow(session),
              ],
            ),
          ),
          if (widget.footer != null) ...[
            const Divider(height: 1),
            SafeArea(top: false, child: widget.footer!),
          ],
        ],
      ),
    );
  }

  Widget _paneRow(String key) {
    final selected = widget.currentPane == key;
    return ListTile(
      leading: Icon(personPaneIcon(key)),
      title: Text(personPaneLabel(key)),
      selected: selected,
      trailing: selected ? const Icon(Icons.check, size: 18) : null,
      onTap: () => widget.onSelectPane(key),
    );
  }

  Widget _chatRow(SessionSummary session) {
    // 只有停在「对话」页才算选中。停在原文 / 摘要 / 档案时，列表里不给任何一行
    // 打上选中底色：那时你根本没在看对话，高亮会让人误以为已经切过去了。
    final selected = session.id == _currentId;
    // 服务端在第一轮结束后会就地推一条 `sessionTitle`。只要这条会话已经
    // 在运行时里有了名字，就用它：列表不该在起名之后还挂着「新对话」。
    final live = widget.controller.machine.runtimeOf(session.id).title;
    final title = (live != null && live.isNotEmpty) ? live : session.title;
    // 不带 starting icon：抽屉只占 75% 宽，一行标题本来就短，
    // 再让出 40pt 给图标，能看到的字数会少一大截。
    // 顶部那四行（原文 / 摘要 / 档案 / 新建对话）是导航，仍需图标做视觉区分。
    return ListTile(
      selected: widget.currentPane == 'consult' && selected,
      contentPadding: const EdgeInsets.only(left: 16, right: 4),
      title: Text(
        title.isEmpty ? '未命名' : title,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
      ),
      subtitle: Text(_clockLabel(session.updatedAt)),
      onTap: () => widget.onSelectChat(session.id),
      trailing: PopupMenuButton<String>(
        tooltip: '更多',
        padding: EdgeInsets.zero,
        onSelected: (value) {
          if (value == 'rename') unawaited(_rename(session));
          if (value == 'delete') unawaited(_delete(session));
        },
        itemBuilder: (context) => const [
          PopupMenuItem(value: 'rename', child: Text('重命名')),
          PopupMenuItem(value: 'delete', child: Text('删除')),
        ],
      ),
    );
  }
}

/// 自动整理开关。抽屉底部固定这一块，滑到哪里都看得到当前状态。
class AutoOrganizeTile extends StatelessWidget {
  const AutoOrganizeTile({
    super.key,
    required this.controller,
    this.statusText,
    this.failed = false,
  });

  final AppController controller;
  final String? statusText;
  final bool failed;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: controller,
      builder: (context, _) {
        final theme = Theme.of(context);
        return SwitchListTile(
          value: controller.autoOrganize,
          onChanged: (value) async {
            try {
              await controller.setAutoOrganize(value);
            } on ApiException catch (error) {
              if (!context.mounted) return;
              ScaffoldMessenger.of(context)
                  .showSnackBar(SnackBar(content: Text(error.message)));
            }
          },
          title: const Text('自动整理'),
          subtitle: statusText == null
              ? null
              : Text(
                  statusText!,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: failed ? theme.colorScheme.error : null,
                  ),
                ),
        );
      },
    );
  }
}

String _clockLabel(String raw) {
  final at = DateTime.tryParse(raw)?.toLocal();
  if (at == null) return '';
  final now = DateTime.now();
  String two(int value) => value.toString().padLeft(2, '0');
  if (at.year == now.year && at.month == now.month && at.day == now.day) {
    return '今天 ${two(at.hour)}:${two(at.minute)}';
  }
  if (at.year == now.year) return '${two(at.month)}-${two(at.day)}';
  return '${at.year}-${two(at.month)}-${two(at.day)}';
}
