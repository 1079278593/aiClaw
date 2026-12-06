import 'package:flutter/material.dart';

import '../src/api_client.dart';
import '../src/app_controller.dart';
import 'ai_theme.dart';
import 'document_reader.dart';
import 'widgets/ai_states.dart';

/// 文档浏览器：根部直接列服务端允许的根目录。
///
/// `knowledge_base` 是主文档库（领域规则、笔记都在这儿），`distill` 是 AI 生成
/// 的摘要（只读，给人核对 AI 到底总结了什么），启用 Trilium 时再加 `trilium`。
///
/// 这里原来顶着「知识库 / 目录」两个页签：前者把 `knowledge_base/index.md` 里
/// 那张表渲染成卡片，后者才是真正的文件树；而「目录」里还挂着一个 `inputs`
/// ——服务端早已把它移出可浏览根（`Document path not allowed`），点进去必然报错。
/// 两个页签指向同一棵树的同一层，用户点哪个都像走错门。现在只剩一条路径：
/// 选根 → 进目录 → 开文件，和 Web 端左侧文件栏一致。
class DocumentBrowser extends StatefulWidget {
  const DocumentBrowser({super.key, required this.controller, required this.onOpen});

  final AppController controller;
  final Future<void> Function(String path) onOpen;

  @override
  State<DocumentBrowser> createState() => _DocumentBrowserState();
}

class _DocumentBrowserState extends State<DocumentBrowser> {
  /// null 表示还在根部；非空时是当前目录的完整路径。
  String? _path;
  String? _error;
  var _loading = false;
  List<TreeEntry> _entries = [];

  List<String> get _roots {
    final roots = ['knowledge_base', 'distill'];
    if (widget.controller.config?.triliumEnabled == true) roots.add('trilium');
    return roots;
  }

  Future<void> _load() async {
    final path = _path;
    if (path == null) return;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final entries = await widget.controller.loadTree(path);
      if (!mounted) return;
      setState(() => _entries = entries);
    } on ApiException catch (error) {
      if (!error.unauthorized && mounted) setState(() => _error = error.message);
    } catch (error) {
      if (mounted) setState(() => _error = '$error');
    }
    if (mounted) setState(() => _loading = false);
  }

  Future<void> _open(String path, {required bool directory}) async {
    if (!directory) {
      await widget.onOpen(path);
      return;
    }
    setState(() {
      _path = path;
      _entries = [];
      _error = null;
    });
    await _load();
  }

  /// 回到上一级；从第一层回到根部时不发请求——根部是固定的几行入口。
  Future<void> _up() async {
    final path = _path;
    if (path == null) return;
    final slash = path.lastIndexOf('/');
    final parent = slash <= 0 ? null : path.substring(0, slash);
    setState(() {
      _path = parent;
      _entries = [];
      _error = null;
    });
    await _load();
  }

  @override
  Widget build(BuildContext context) {
    final path = _path;
    return Column(
      children: [
        if (path != null) _breadcrumb(path),
        Expanded(child: path == null ? _rootList() : _directoryView()),
      ],
    );
  }

  /// 根部的三行入口。数量留给目录层：根是概念入口，不是一层可数的目录，
  /// 在这里堆篇数反而会和下面「目录带篇数」的规则打架。
  Widget _rootList() {
    final rows = <Widget>[
      for (final root in _roots)
        _row(
          icon: _rootIcon(root),
          title: root,
          subtitle: _rootSubtitle(root),
          onTap: () => _open(root, directory: true),
        ),
    ];
    return _list(rows);
  }

  Widget _directoryView() {
    if (_loading) return const AiLoading();
    if (_error != null) return AiErrorState(message: _error!, onRetry: _load);
    if (_entries.isEmpty) {
      return const AiEmptyState(
        icon: Icons.folder_open_outlined,
        title: '空目录',
        detail: '这个目录下还没有文件。',
      );
    }
    return _list([
      for (final entry in _entries)
        _row(
          icon: entry.kind == 'directory' ? Icons.folder_outlined : Icons.description_outlined,
          title: entry.name,
          count: entry.kind == 'directory' ? entry.count : null,
          onTap: () => _open(entry.path, directory: entry.kind == 'directory'),
          chevron: entry.kind == 'directory',
        ),
    ]);
  }

  Widget _list(List<Widget> rows) {
    return ListView.separated(
      // 和聊天 / 人物 / 心得同一套：左右 16、顶部 8、底部 24、卡片间距 8。
      padding: AiCardRow.listPadding,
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

  static IconData _rootIcon(String root) {
    return switch (root) {
      'distill' => Icons.auto_awesome_outlined,
      'trilium' => Icons.hub_outlined,
      _ => Icons.menu_book_outlined,
    };
  }

  static String _rootSubtitle(String root) {
    return switch (root) {
      'distill' => 'AI 生成的摘要，只读',
      'trilium' => 'Trilium 笔记，只读',
      _ => '主文档库：领域规则与笔记',
    };
  }

  /// 一行文件 / 目录。目录带 › 和篇数，文件不带——文件点开是阅读器，不是一个层级。
  ///
  /// 篇数参照心得文件夹：右侧小号灰字 + 等宽数字，后面才是箭头。根部入口与
  /// 目录层走同一个 `_row`，所以四种列表行的节奏一致。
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

class DocumentsPage extends StatelessWidget {
  const DocumentsPage({super.key, required this.controller});
  final AppController controller;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(toolbarHeight: 48, title: const Text('文档')),
      body: DocumentBrowser(
        controller: controller,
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
