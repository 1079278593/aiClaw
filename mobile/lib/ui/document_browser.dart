import 'package:flutter/material.dart';

import '../src/api_client.dart';
import '../src/app_controller.dart';
import 'ai_theme.dart';
import 'document_reader.dart';
import 'widgets/ai_states.dart';

class DocumentBrowser extends StatefulWidget {
  const DocumentBrowser({super.key, required this.controller, required this.onOpen});

  final AppController controller;
  final Future<void> Function(String path) onOpen;

  @override
  State<DocumentBrowser> createState() => _DocumentBrowserState();
}

class _DocumentBrowserState extends State<DocumentBrowser> {
  var _segment = 0;
  String? _path;
  String? _error;
  var _loading = false;
  List<KnowledgeBase> _bases = [];
  List<TreeEntry> _entries = [];

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      if (_segment == 0 && _path == null) {
        _bases = await widget.controller.loadKnowledge();
      } else {
        _entries = await widget.controller.loadTree(_path ?? _rootPath());
      }
    } on ApiException catch (error) {
      if (!error.unauthorized) _error = error.message;
    } catch (error) {
      _error = '$error';
    }
    if (mounted) setState(() => _loading = false);
  }

  String _rootPath() {
    final trilium = widget.controller.config?.triliumEnabled == true;
    if (_segment == 0) return 'knowledge_base';
    return trilium ? 'knowledge_base' : 'knowledge_base';
  }

  List<String> get _roots {
    final roots = ['knowledge_base', 'inputs'];
    if (widget.controller.config?.triliumEnabled == true) roots.add('trilium');
    return roots;
  }

  Future<void> _open(String path, {required bool directory}) async {
    if (directory) {
      setState(() => _path = path);
      await _load();
      return;
    }
    await widget.onOpen(path);
  }

  @override
  Widget build(BuildContext context) {
    final atRoot = _path == null;
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(AiSpace.s2, AiSpace.s1, AiSpace.s2, 0),
          child: SizedBox(
            width: double.infinity,
            child: SegmentedButton<int>(
              segments: const [
                ButtonSegment(value: 0, label: Text('知识库')),
                ButtonSegment(value: 1, label: Text('目录')),
              ],
              showSelectedIcon: false,
              selected: {_segment},
              onSelectionChanged: (value) {
                setState(() {
                  _segment = value.first;
                  _path = null;
                });
                _load();
              },
            ),
          ),
        ),
        if (!atRoot)
          Padding(
            padding: const EdgeInsets.fromLTRB(AiSpace.s1, AiSpace.s1, AiSpace.s2, 0),
            child: InkWell(
              borderRadius: BorderRadius.circular(AiRadius.small),
              onTap: () {
                final slash = _path!.lastIndexOf('/');
                setState(() => _path = slash <= 0 ? null : _path!.substring(0, slash));
                _load();
              },
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 8),
                child: Row(
                  children: [
                    const Icon(Icons.arrow_back, size: 18),
                    const SizedBox(width: 6),
                    Expanded(
                      child: Text(
                        _path!,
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
          ),
        Expanded(child: _body(atRoot)),
      ],
    );
  }

  Widget _body(bool atRoot) {
    if (_loading) return const AiLoading();
    if (_error != null) {
      return AiErrorState(message: _error!, onRetry: _load);
    }
    final rows = <Widget>[];
    if (_segment == 0 && atRoot) {
      if (_bases.isEmpty) {
        return const AiEmptyState(
          icon: Icons.menu_book_outlined,
          title: '还没有知识库',
          detail: '在服务端建一个知识库目录，这里就会出现。',
        );
      }
      for (final base in _bases) {
        rows.add(_row(
          icon: Icons.menu_book_outlined,
          title: base.name,
          subtitle: base.description,
          count: base.fileCount,
          onTap: () => _open('knowledge_base/${base.name}', directory: true),
        ));
      }
    } else if (_segment == 1 && atRoot) {
      for (final root in _roots) {
        rows.add(_row(
          icon: Icons.folder_outlined,
          title: root,
          onTap: () => _open(root, directory: true),
        ));
      }
    } else {
      if (_entries.isEmpty) {
        return const AiEmptyState(
          icon: Icons.folder_open_outlined,
          title: '空目录',
          detail: '这个目录下还没有文件。',
        );
      }
      for (final entry in _entries) {
        final directory = entry.kind == 'directory';
        rows.add(_row(
          icon: directory ? Icons.folder_outlined : Icons.description_outlined,
          title: entry.name,
          count: directory ? entry.count : null,
          onTap: () => _open(entry.path, directory: directory),
          chevron: directory,
        ));
      }
    }
    return ListView.separated(
      // 和聊天 / 人物 / 心得同一套：左右 16、顶部 8、底部 24、卡片间距 8。
      // 原来是间距 2，四类列表里只有这里贴成一摞，看着像另一个页面。
      padding: AiCardRow.listPadding,
      itemCount: rows.length,
      separatorBuilder: (_, _) => const SizedBox(height: AiCardRow.gap),
      itemBuilder: (context, index) => rows[index],
    );
  }

  /// 一行文件 / 目录。目录带 › 和篇数，文件不带——文件点开是阅读器，不是一个层级。
  ///
  /// 篇数参照心得文件夹：右侧小号灰字 + 等宽数字，后面才是箭头。深度浅的
  /// 目录（知识库根下的库）也走同一个 `_row`，所以四种列表行的节奏一致。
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
              const SizedBox(width: 12),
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
                const SizedBox(width: 8),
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
