import 'package:flutter/material.dart';

import '../src/api_client.dart';
import '../src/app_controller.dart';
import 'ai_theme.dart';
import 'document_reader.dart';
import 'widgets/ai_states.dart';

/// 一层文档列表：根部（[path] 为 null）或某个目录。
///
/// 两种宿主，行为不同，但列表本身只有一套：
///
/// - **手机 / 整页**（`embedded: false`）：点目录 push 一个完整的
///   [DocumentBrowserPage]。以前是在同一个控件里换 `_path`，看起来像展开一层、
///   顶栏不动、也退不出去——和心得、人物、会话的「列表 → 详情」不是一回事。
/// - **平板侧栏**（`embedded: true`）：侧栏只有一列宽，push 整页会把三栏布局
///   顶掉，所以在当前面板里换一层，顶部留一行返回。
///
/// `knowledge_base` 是主文档库（领域规则、笔记都在这儿），`distill` 是 AI 生成
/// 的摘要（只读，给人核对 AI 到底总结了什么），启用 Trilium 时再加 `trilium`。
/// 根集合由服务端 `/api/documents/roots` 给，前端不再自己拼一份。
class DocumentBrowser extends StatefulWidget {
  const DocumentBrowser({
    super.key,
    required this.controller,
    required this.onOpen,
    this.path,
    this.embedded = true,
  });

  final AppController controller;
  final Future<void> Function(String path) onOpen;

  /// null 表示根部：只列服务端允许的浏览根。
  final String? path;

  /// 嵌在分栏侧栏里为 true：点目录在当前面板里换一层，不 push 整页。
  final bool embedded;

  @override
  State<DocumentBrowser> createState() => _DocumentBrowserState();
}

class _DocumentBrowserState extends State<DocumentBrowser> {
  String? _path;
  String? _error;
  var _loading = false;
  List<TreeEntry> _entries = [];

  @override
  void initState() {
    super.initState();
    _path = widget.path;
    _load();
  }

  @override
  void didUpdateWidget(DocumentBrowser oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.path != widget.path) {
      _path = widget.path;
      _entries = [];
      _error = null;
      _load();
    }
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    final path = _path;
    try {
      final entries = path == null
          ? await widget.controller.loadTreeRoots()
          : await widget.controller.loadTree(path);
      if (!mounted) return;
      setState(() => _entries = entries);
    } on ApiException catch (error) {
      if (!error.unauthorized && mounted) setState(() => _error = error.message);
    } catch (error) {
      if (mounted) setState(() => _error = '$error');
    }
    if (mounted) setState(() => _loading = false);
  }

  /// 点一行。文件交给宿主打开；目录看宿主是不是分栏。
  Future<void> _open(TreeEntry entry) async {
    if (entry.kind != 'directory') {
      await widget.onOpen(entry.path);
      return;
    }
    if (!widget.embedded) {
      await Navigator.of(context).push(MaterialPageRoute<void>(
        builder: (_) => DocumentBrowserPage(
          controller: widget.controller,
          path: entry.path,
          onOpen: widget.onOpen,
        ),
      ));
      return;
    }
    setState(() {
      _path = entry.path;
      _entries = [];
      _error = null;
    });
    await _load();
  }

  /// 分栏模式回到上一级；从第一层回到根部时不发请求之外的额外动作。
  Future<void> _up() async {
    final path = _path;
    if (path == null) return;
    final slash = path.lastIndexOf('/');
    setState(() {
      _path = slash <= 0 ? null : path.substring(0, slash);
      _entries = [];
      _error = null;
    });
    await _load();
  }

  @override
  Widget build(BuildContext context) {
    final path = _path;
    final showBreadcrumb = widget.embedded && path != null;
    return Column(
      children: [
        if (showBreadcrumb) _breadcrumb(path),
        Expanded(
          child: RefreshIndicator(
            onRefresh: _load,
            child: _body(),
          ),
        ),
      ],
    );
  }

  Widget _body() {
    if (_loading && _entries.isEmpty) return const AiLoading();
    if (_error != null) {
      return AiScrollableState(
        onRefresh: _load,
        child: AiErrorState(message: _error!, onRetry: _load),
      );
    }
    if (_entries.isEmpty) {
      return AiScrollableState(
        onRefresh: _load,
        child: _path == null
            ? const AiEmptyState(
                icon: Icons.folder_open_outlined,
                title: '没有可浏览的目录',
                detail: '服务端还没建好知识库目录。',
              )
            : const AiEmptyState(
                icon: Icons.folder_open_outlined,
                title: '空目录',
                detail: '这个目录下还没有文件。',
              ),
      );
    }
    return _list([
      for (final entry in _entries)
        _row(
          icon: entry.kind == 'directory' ? Icons.folder_outlined : Icons.description_outlined,
          title: entry.name,
          // 根部补一句用途：三行光看英文目录名看不出哪一层是只读派生物。
          subtitle: _path == null ? _rootSubtitle(entry.name) : null,
          // 目录带篇数（服务端递归统计），文件不带——文件没有下一层可数。
          count: entry.kind == 'directory' && entry.count > 0 ? entry.count : null,
          onTap: () => _open(entry),
          chevron: entry.kind == 'directory',
        ),
    ]);
  }

  Widget _list(List<Widget> rows) {
    return ListView.separated(
      // 和聊天 / 人物 / 心得同一套：左右 16、顶部 8、底部 24、卡片间距 8。
      padding: AiCardRow.listPadding,
      physics: const AlwaysScrollableScrollPhysics(),
      itemCount: rows.length,
      separatorBuilder: (_, _) => const SizedBox(height: AiCardRow.gap),
      itemBuilder: (context, index) => rows[index],
    );
  }

  Widget _breadcrumb(String path) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(AiSpace.s1, AiSpace.s1, AiSpace.s2, 0),
      child: InkWell(
        borderRadius: BorderRadius.circular(AiRadius.small),
        onTap: _up,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: AiSpace.half, vertical: AiSpace.s1),
          child: Row(
            children: [
              const Icon(Icons.arrow_back, size: 18),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  path,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: Theme.of(context).textTheme.bodySmall?.copyWith(
                        color: AiTokens.of(context).muted,
                      ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  static String _rootSubtitle(String root) {
    return switch (root) {
      'distill' => 'AI 生成的摘要，只读',
      'trilium' => 'Trilium 笔记，只读',
      'knowledge_base' => '主文档库：领域规则与笔记',
      _ => '',
    };
  }

  /// 一行文件 / 目录。目录带 › 和篇数，文件不带。
  ///
  /// 篇数参照心得文件夹：右侧小号灰字 + 等宽数字，后面才是箭头。根部和目录层
  /// 走同一个 `_row`，所以两层列表行的节奏一致。
  Widget _row({
    required IconData icon,
    required String title,
    String? subtitle,
    int? count,
    required VoidCallback onTap,
    bool chevron = true,
  }) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Material(
      color: scheme.surfaceContainerLow,
      borderRadius: BorderRadius.circular(AiRadius.card),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: AiCardRow.frame(
          child: Row(
            children: [
              Icon(icon, size: 20, color: scheme.onSurfaceVariant),
              const SizedBox(width: AiSpace.snug),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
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
                    if (subtitle != null && subtitle.isNotEmpty) ...[
                      const SizedBox(height: 2),
                      Text(
                        subtitle,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.labelSmall?.copyWith(
                          color: AiTokens.of(context).muted,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
              if (count != null) ...[
                const SizedBox(width: AiSpace.s1),
                Text(
                  '$count',
                  style: theme.textTheme.labelSmall?.copyWith(
                    color: AiTokens.of(context).muted,
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
              ],
              if (chevron) ...[
                const SizedBox(width: 2),
                Icon(Icons.chevron_right, size: 18, color: scheme.outline),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

/// 一个目录的完整一页：顶栏是目录名，返回就是上一级。
///
/// 手机端点进目录应该和「会话 → 对话」「人物 → 档案」一样是一次页面切换，
/// 而不是同一页里换一份列表——后者退不出去，也看不出自己在第几层。
class DocumentBrowserPage extends StatelessWidget {
  const DocumentBrowserPage({
    super.key,
    required this.controller,
    required this.path,
    required this.onOpen,
  });

  final AppController controller;
  final String path;
  final Future<void> Function(String path) onOpen;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        toolbarHeight: AiPageTitle.height,
        title: Text(documentFolderName(path), maxLines: 1, overflow: TextOverflow.ellipsis),
      ),
      body: DocumentBrowser(
        controller: controller,
        onOpen: onOpen,
        path: path,
        embedded: false,
      ),
    );
  }
}

/// 顶栏标题用的目录名：取最后一段，根部用它的用途说明太长了，还是原名。
String documentFolderName(String path) {
  final trimmed = path.replaceAll('\\', '/').replaceAll(RegExp(r'/+$'), '');
  final slash = trimmed.lastIndexOf('/');
  return slash < 0 ? trimmed : trimmed.substring(slash + 1);
}

class DocumentsPage extends StatelessWidget {
  const DocumentsPage({super.key, required this.controller});
  final AppController controller;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(toolbarHeight: AiPageTitle.height, title: const Text('文档')),
      body: DocumentBrowser(
        controller: controller,
        embedded: false,
        onOpen: (path) async {
          final opened = await controller.openDocumentAt(path);
          if (!context.mounted) return;
          if (!opened) {
            ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(controller.documentNotice ?? '打不开')));
            return;
          }
          await Navigator.of(context).push(MaterialPageRoute<void>(
            builder: (_) => DocumentReaderPage(controller: controller),
          ));
        },
      ),
    );
  }
}
