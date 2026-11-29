import 'package:flutter/material.dart';

import '../src/api_client.dart';
import '../src/app_controller.dart';
import '../src/reflection_groups.dart';
import 'ai_theme.dart';
import 'chat_page.dart';
import 'widgets/ai_states.dart';

class SessionListPage extends StatefulWidget {
  const SessionListPage({
    super.key,
    required this.controller,
    this.pushChat = true,
    this.restoreLast = true,
  });
  final AppController controller;
  final bool pushChat;
  final bool restoreLast;

  @override
  State<SessionListPage> createState() => _SessionListPageState();
}

class _SessionListPageState extends State<SessionListPage> {
  String? _error;
  bool _restored = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      await widget.controller.refreshSessions();
      if (!mounted || _restored || !widget.restoreLast) return;
      _restored = true;
      final lastId = await widget.controller.lastActiveSessionId();
      if (!mounted || lastId == null) return;
      final exists = widget.controller.sessions.any((session) => session.id == lastId);
      if (exists) _open(lastId);
    } on ApiException catch (error) {
      if (!mounted || error.unauthorized) return;
      setState(() => _error = error.message);
    } on Object catch (error) {
      if (mounted) setState(() => _error = '$error');
    }
  }

  void _open(String sessionId) {
    widget.controller.openSession(sessionId);
    if (!widget.pushChat) {
      Navigator.of(context).maybePop();
      return;
    }
    Navigator.of(context).push(MaterialPageRoute(
      builder: (_) => ChatPage(controller: widget.controller, sessionId: sessionId),
    ));
  }

  Future<void> _create() async {
    try {
      final created = await widget.controller.createSession();
      if (!mounted || created.id.isEmpty) return;
      _open(created.id);
    } on ApiException catch (error) {
      if (!mounted || error.unauthorized) return;
      setState(() => _error = error.message);
    }
  }

  Future<void> _rename(SessionSummary session) async {
    final title = TextEditingController(text: session.title);
    final next = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('重命名'),
        content: TextField(controller: title, autofocus: true),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context), child: const Text('取消')),
          TextButton(onPressed: () => Navigator.pop(context, title.text.trim()), child: const Text('保存')),
        ],
      ),
    );
    title.dispose();
    if (next == null || next.isEmpty || !mounted) return;
    try {
      await widget.controller.renameSession(session.id, next);
    } on ApiException catch (error) {
      if (!mounted || error.unauthorized) return;
      setState(() => _error = error.message);
    }
  }

  Future<void> _delete(SessionSummary session) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('删除会话'),
        content: Text('删除「${session.title.isEmpty ? '未命名' : session.title}」？'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('取消')),
          TextButton(onPressed: () => Navigator.pop(context, true), child: const Text('删除')),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    try {
      await widget.controller.deleteSession(session.id);
    } on ApiException catch (error) {
      if (!mounted || error.unauthorized) return;
      setState(() => _error = error.message);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Scaffold(
      appBar: AppBar(
        toolbarHeight: 48,
        title: ListenableBuilder(
          listenable: widget.controller,
          builder: (context, _) {
            final accountId = widget.controller.config?.accountId ?? '';
            return Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                const Text('会话'),
                if (accountId.isNotEmpty)
                  Text(
                    accountId,
                    style: theme.textTheme.labelSmall?.copyWith(
                      color: AiTokens.of(context).muted,
                    ),
                  ),
              ],
            );
          },
        ),
        actions: [
          // 新建从悬浮按钮挪到顶栏：FAB 会一直压住列表最后一条，
          // 而这个动作是「开始一段新对话」，和右上角其它「新建」符号一致。
          IconButton(
            onPressed: _create,
            tooltip: '新建会话',
            icon: const Icon(Icons.add_comment_outlined),
          ),
          const SizedBox(width: 4),
        ],
      ),
      body: RefreshIndicator(
        onRefresh: widget.controller.refreshSessions,
        child: ListenableBuilder(
          listenable: widget.controller,
          builder: (context, _) {
            if (_error != null) {
              return AiScrollableState(
                onRefresh: widget.controller.refreshSessions,
                child: AiErrorState(message: _error!, onRetry: _load),
              );
            }
            final sessions = widget.controller.sessions;
            if (sessions.isEmpty) {
              return AiScrollableState(
                onRefresh: widget.controller.refreshSessions,
                child: const AiEmptyState(
                  icon: Icons.chat_bubble_outline,
                  title: '还没有会话',
                  detail: '点右上角新建一条，或者直接发消息开始。',
                ),
              );
            }
            return ListView.separated(
              physics: const AlwaysScrollableScrollPhysics(),
              // 卡片间距 8、页面左右 16、上下 8 / 24：和人物首页同一套
              // （design/03 卡片行的取舍：内边距 12，卡片间距 8）。
              // 原来是 2，卡片几乎贴在一起，「一条一条」读不出来。
              padding: const EdgeInsets.fromLTRB(AiSpace.s2, AiSpace.s1, AiSpace.s2, AiSpace.s3),
              itemCount: sessions.length,
              separatorBuilder: (_, _) => const SizedBox(height: AiSpace.s1),
              itemBuilder: (context, index) {
                final session = sessions[index];
                return _SessionRow(
                  title: session.title.isEmpty ? '未命名' : session.title,
                  updatedAt: session.updatedAt,
                  onTap: () => _open(session.id),
                  onRename: () => _rename(session),
                  onDelete: () => _delete(session),
                );
              },
            );
          },
        ),
      ),
    );
  }
}

/// 一条会话。
///
/// 不用裸 ListTile：标题、时间、菜单三样东西之间的垂直节奏要压紧，
/// 而且要让时间在副标题行末尾、和标题左对齐，一行读完就知道「哪条、什么时候」。
class _SessionRow extends StatelessWidget {
  const _SessionRow({
    required this.title,
    required this.updatedAt,
    required this.onTap,
    required this.onRename,
    required this.onDelete,
  });

  final String title;
  final String updatedAt;
  final VoidCallback onTap;
  final VoidCallback onRename;
  final VoidCallback onDelete;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final when = reflectionRowTimeLabel(updatedAt, DateTime.now());
    return Material(
      color: scheme.surfaceContainerLow,
      borderRadius: BorderRadius.circular(AiRadius.card),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 12, 4, 12),
          child: Row(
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
                    if (when.isNotEmpty) ...[
                      const SizedBox(height: 2),
                      Text(
                        when,
                        style: theme.textTheme.labelSmall?.copyWith(
                          color: AiTokens.of(context).muted,
                          fontFeatures: const [FontFeature.tabularFigures()],
                        ),
                      ),
                    ],
                  ],
                ),
              ),
              PopupMenuButton<String>(
                tooltip: '更多',
                iconColor: AiTokens.of(context).muted,
                padding: EdgeInsets.zero,
                onSelected: (value) {
                  if (value == 'rename') onRename();
                  if (value == 'delete') onDelete();
                },
                itemBuilder: (context) => const [
                  PopupMenuItem(value: 'rename', child: Text('重命名')),
                  PopupMenuItem(value: 'delete', child: Text('删除')),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}
