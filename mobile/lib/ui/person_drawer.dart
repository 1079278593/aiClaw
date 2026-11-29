import 'dart:async';

import 'package:flutter/material.dart';

import '../src/api_client.dart';
import '../src/app_controller.dart';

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
    return Column(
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
              _paneRow('raw', Icons.chat_bubble_outline, '原文'),
              _paneRow('digest', Icons.subject, '摘要'),
              _paneRow('profile', Icons.badge_outlined, '档案'),
              ListTile(
                leading: const Icon(Icons.add),
                title: const Text('新建对话'),
                onTap: widget.onCreateChat,
              ),
              const Divider(),
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 4),
                child: Text('对话', style: theme.textTheme.labelMedium),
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
    );
  }

  Widget _paneRow(String key, IconData icon, String label) {
    final selected = widget.currentPane == key;
    return ListTile(
      leading: Icon(icon),
      title: Text(label),
      selected: selected,
      trailing: selected ? const Icon(Icons.check, size: 18) : null,
      onTap: () => widget.onSelectPane(key),
    );
  }

  Widget _chatRow(SessionSummary session) {
    final selected = session.id == _currentId;
    return ListTile(
      selected: selected,
      leading: const Icon(Icons.forum_outlined),
      title: Text(
        session.title.isEmpty ? '未命名' : session.title,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
      ),
      subtitle: Text(_clockLabel(session.updatedAt)),
      onTap: () => widget.onSelectChat(session.id),
      trailing: PopupMenuButton<String>(
        tooltip: '更多',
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
