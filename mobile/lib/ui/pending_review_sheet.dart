/// 提案的「先看再定」环节。
///
/// 起因：气泡里原来只有一颗「应用」。用户看不到这一条提案到底改了什么，
/// 只能凭上一轮的对话猜；猜错就得去知识区改回来。而 `GET /api/pending/:id`
/// 本来就返回了 `base` 与 `proposed`，只是没人展示。
///
/// 现在的流程是「点『查看改动』→ 读对比 → 再决定应用/丢弃」：
/// 应用是不可撤销的（覆盖没有旧副本，见 plan_reflections_chat §14），
/// 所以确认动作必须排在看之后，不能和入口合成一颗按钮。
library;

import 'package:flutter/material.dart';

import '../src/api_client.dart';
import '../src/app_controller.dart';
import '../src/text_diff.dart';
import 'ai_theme.dart';
import 'widgets/ai_diff_view.dart';

/// 一次对比的结果。`null` 表示用户什么都没做就关掉了。
enum PendingReviewOutcome {
  applied,
  dismissed,

  /// 应用成功，并且用户选了「看这篇」。
  ///
  /// 应用之后最自然的下一步是看一眼结果，而这一条提案的 `target` 就在手上。
  /// 让用户自己退出对话、回到文件夹、再找到那一篇，是把一件已经确定的事重新变麻烦。
  appliedAndOpen,

  /// 只是去看这篇，没有应用。
  openOnly,
}

/// 打开一条提案的对比弹层。
///
/// 返回 [PendingReviewOutcome.applied] 时调用方应把自己那颗按钮标成已完成。
Future<PendingReviewOutcome?> showPendingReview(
  BuildContext context,
  AppController controller, {
  required String id,
  required String target,
  required String changeLabel,
}) {
  return showModalBottomSheet<PendingReviewOutcome>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    builder: (sheetContext) => FractionallySizedBox(
      heightFactor: 0.92,
      child: _PendingReviewSheet(
        controller: controller,
        id: id,
        target: target,
        changeLabel: changeLabel,
      ),
    ),
  );
}

class _PendingReviewSheet extends StatefulWidget {
  const _PendingReviewSheet({
    required this.controller,
    required this.id,
    required this.target,
    required this.changeLabel,
  });

  final AppController controller;
  final String id;
  final String target;
  final String changeLabel;

  @override
  State<_PendingReviewSheet> createState() => _PendingReviewSheetState();
}

class _PendingReviewSheetState extends State<_PendingReviewSheet> {
  var _loading = true;
  var _busy = false;
  String? _error;
  String _base = '';
  String _proposed = '';
  String _frontMatter = '';
  String _summary = '';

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
      final payload = await widget.controller.api.getJson(
        apiUri(widget.controller.baseUrl, '/api/pending/${widget.id}'),
        token: widget.controller.token,
      );
      if (!mounted) return;
      final meta = payload['meta'];
      setState(() {
        _base = '${payload['base'] ?? ''}';
        _proposed = '${payload['proposed'] ?? ''}';
        _frontMatter = '${payload['frontMatter'] ?? ''}';
        _summary = meta is Map ? '${meta['summary'] ?? ''}' : '';
        _loading = false;
      });
    } on ApiException catch (error) {
      if (!mounted) return;
      setState(() {
        _error = error.statusCode == 404
            ? '这条提案已经不在了——可能已在别处应用或丢弃。'
            : error.message;
        _loading = false;
      });
    }
  }

  Future<void> _apply({bool openAfter = false}) async {
    if (_busy) return;
    setState(() => _busy = true);
    final error = await widget.controller.applyPending(widget.id);
    if (!mounted) return;
    setState(() => _busy = false);
    if (error != null) {
      // 冲突 / 失效都留在这一页：用户刚读完的对比还在，能看到自己点的是哪一条。
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(error)));
      return;
    }
    Navigator.of(context).pop(
      openAfter ? PendingReviewOutcome.appliedAndOpen : PendingReviewOutcome.applied,
    );
  }

  /// 不应用、只是去看这篇现在的样子。
  ///
  /// 「看这篇」必须允许在读之前就点——它回答的是「我想先看看原文长什么样」，
  /// 不该逼人先应用再看。所以这里直接带着 target 退出去。
  void _openTarget() {
    if (_busy) return;
    Navigator.of(context).pop(PendingReviewOutcome.openOnly);
  }

  Future<void> _dismiss() async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await widget.controller.api.sendJson(
        'POST',
        apiUri(widget.controller.baseUrl, '/api/pending/${widget.id}/dismiss'),
        token: widget.controller.token,
        body: const {},
      );
      await widget.controller.refreshPendingBadge();
      if (!mounted) return;
      Navigator.of(context).pop(PendingReviewOutcome.dismissed);
    } on ApiException catch (error) {
      if (!mounted) return;
      setState(() => _busy = false);
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(error.message)));
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(AiSpace.s2, AiSpace.s1, AiSpace.s1, 0),
          child: Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      '查看改动',
                      style: theme.textTheme.titleSmall?.copyWith(
                        fontWeight: FontWeight.w600,
                        color: scheme.onSurface,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      '${widget.changeLabel} · ${widget.target}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.labelSmall?.copyWith(
                        color: AiTokens.of(context).muted,
                      ),
                    ),
                  ],
                ),
              ),
              IconButton(
                tooltip: '关闭',
                onPressed: _busy ? null : () => Navigator.of(context).pop(),
                icon: const Icon(Icons.close, size: 20),
              ),
            ],
          ),
        ),
        if (_summary.isNotEmpty)
          Padding(
            padding: const EdgeInsets.fromLTRB(AiSpace.s2, AiSpace.half, AiSpace.s2, 0),
            child: Align(
              alignment: Alignment.centerLeft,
              child: Text(
                _summary,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: scheme.onSurfaceVariant,
                ),
              ),
            ),
          ),
        const SizedBox(height: AiSpace.s1),
        Divider(height: 1, color: scheme.outlineVariant),
        Expanded(
          child: _loading
              ? const Center(
                  child: SizedBox(
                    width: 22,
                    height: 22,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  ),
                )
              : _error != null
                  ? _errorBody(theme)
                  : _diffBody(theme, scheme),
        ),
        if (!_loading && _error == null) _actionBar(theme),
      ],
    );
  }

  Widget _errorBody(ThemeData theme) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(AiSpace.s3),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(_error!, textAlign: TextAlign.center, style: theme.textTheme.bodyMedium),
            const SizedBox(height: AiSpace.s2),
            FilledButton.tonal(onPressed: _load, child: const Text('重试')),
          ],
        ),
      ),
    );
  }

  Widget _diffBody(ThemeData theme, ColorScheme scheme) {
    // 单栏逐行对比，不是并排两篇文章：改动的行紧挨在一起，阅读顺序
    // 本身就是对比顺序（见 `widgets/ai_diff_view.dart` 顶部说明）。
    // 摘要已在顶栏显示过一次，这里不再重复。
    final lines = diffLines(_base, _proposed);
    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(AiSpace.s2, AiSpace.s2, AiSpace.s2, AiSpace.s1),
      child: AiDiffView(
        lines: lines,
        summary: summarizeDiff(lines),
        // 正文以上那几行（标题 / 时间戳）本就不由正文决定，应用时按 meta 重拼。
        // 单独标出来，否则对比里缺了它，看起来像要被删掉。
        fixedBlock: _frontMatter.isEmpty
            ? null
            : AiDiffFixedBlock(text: _frontMatter, label: '标题与时间戳'),
      ),
    );
  }

  Widget _actionBar(ThemeData theme) {
    return SafeArea(
      top: false,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(AiSpace.s2, AiSpace.s1, AiSpace.s2, AiSpace.s2),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Expanded(
                  child: OutlinedButton(
                    onPressed: _busy ? null : _dismiss,
                    child: const Text('丢弃'),
                  ),
                ),
                const SizedBox(width: AiSpace.s1),
                Expanded(
                  child: OutlinedButton(
                    // 先看原文再决定，不必先应用：这一颗不改变任何东西。
                    onPressed: _busy ? null : _openTarget,
                    child: const Text('看这篇'),
                  ),
                ),
              ],
            ),
            const SizedBox(height: AiSpace.s1),
            Row(
              children: [
                Expanded(
                  child: FilledButton(
                    onPressed: _busy ? null : _apply,
                    child: _busy
                        ? const SizedBox(
                            width: 16,
                            height: 16,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Text('确认应用'),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
