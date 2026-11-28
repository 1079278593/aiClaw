import 'dart:async';

import 'package:flutter/material.dart';

import '../src/api_client.dart';
import '../src/app_controller.dart';

/// 一个人的对话列表。
///
/// 手机上从右侧滑出（宽 3/4），iPad 上弹底部面板，两处共用这一份：
/// 新建、切换、改名、删除都在这里，人物页不再单独放一排按钮。
///
/// 列表自己拉接口，父组件只通过 [onSelect] 接收选中的会话 id。
class PersonChatList extends StatefulWidget {
  const PersonChatList({
    super.key,
    required this.controller,
    required this.personId,
    this.currentId,
    required this.onSelect,
    this.footer,
    this.padding = EdgeInsets.zero,
  });

  final AppController controller;
  final String personId;
  final String? currentId;
  final ValueChanged<String> onSelect;

  /// 列表底部的设置区（自动整理开关）。由调用方传，避免这里再读一遍人物详情。
  final Widget? footer;

  final EdgeInsets padding;

  @override
  State<PersonChatList> createState() => _PersonChatListState();
}

class _PersonChatListState extends State<PersonChatList> {
  var _sessions = <SessionSummary>[];
  var _loading = true;
  var _busy = false;
  String? _error;
  String? _currentId;

  @override
  void initState() {
    super.initState();
    _currentId = widget.currentId;
    _load();
  }

  @override
  void didUpdateWidget(PersonChatList oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.currentId != widget.currentId) {
      _currentId = widget.currentId;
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

  Future<void> _create() async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      final created = await widget.controller.createPersonSession(widget.personId);
      if (!mounted || created.id.isEmpty) return;
      setState(() {
        _sessions = [created, ..._sessions.where((session) => session.id != created.id)];
        _currentId = created.id;
      });
      widget.onSelect(created.id);
    } on ApiException catch (error) {
      if (!mounted) return;
      setState(() => _error = error.message);
    } finally {
      if (mounted) setState(() => _busy = false);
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
        // 删掉当前的：还有别的就留在这张列表里选（关掉时父组件会拉到最新），
        // 删光了才通知父组件清空。这里不主动关闭列表。
        if (rest.isEmpty) widget.onSelect('');
      }
    } on ApiException catch (error) {
      if (!mounted) return;
      setState(() => _error = error.message);
    }
  }

  void _select(SessionSummary session) {
    if (_currentId == session.id) {
      widget.onSelect(session.id);
      return;
    }
    setState(() => _currentId = session.id);
    widget.onSelect(session.id);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: widget.padding,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 16, 8, 8),
            child: Row(
              children: [
                Expanded(
                  child: Text('对话', style: theme.textTheme.titleMedium),
                ),
                IconButton(
                  onPressed: () => Navigator.of(context).maybePop(),
                  icon: const Icon(Icons.close),
                  tooltip: '关闭',
                ),
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
            child: FilledButton.icon(
              onPressed: _busy ? null : _create,
              icon: const Icon(Icons.add),
              label: const Text('新建对话'),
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
          Expanded(
            child: _loading
                ? const Center(child: CircularProgressIndicator())
                : _sessions.isEmpty
                    ? const Center(child: Text('还没有对话'))
                    : ListView.builder(
                        itemCount: _sessions.length,
                        itemBuilder: (context, index) {
                          final session = _sessions[index];
                          final selected = session.id == _currentId;
                          return ListTile(
                            selected: selected,
                            selectedTileColor: theme.colorScheme.primaryContainer.withValues(alpha: 0.45),
                            title: Text(
                              session.title.isEmpty ? '未命名' : session.title,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                            subtitle: Text(
                              _clockLabel(session.updatedAt),
                              style: theme.textTheme.bodySmall,
                            ),
                            onTap: () => _select(session),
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
                        },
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
}

/// 自动整理开关。手机从人物页滑出列表时带整理状态，iPad 只带开关。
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

String _clockLabel(String raw) {  final at = DateTime.tryParse(raw)?.toLocal();
  if (at == null) return '';
  final now = DateTime.now();
  String two(int value) => value.toString().padLeft(2, '0');
  if (at.year == now.year && at.month == now.month && at.day == now.day) {
    return '今天 ${two(at.hour)}:${two(at.minute)}';
  }
  if (at.year == now.year) return '${two(at.month)}-${two(at.day)}';
  return '${at.year}-${two(at.month)}-${two(at.day)}';
}
