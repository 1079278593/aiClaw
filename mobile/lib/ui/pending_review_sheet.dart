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
import 'ai_theme.dart';

/// 一次对比的结果。`null` 表示用户什么都没做就关掉了。
enum PendingReviewOutcome { applied, dismissed }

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

  Future<void> _apply() async {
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
    Navigator.of(context).pop(PendingReviewOutcome.applied);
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
    // 两份都整块可滚。以前它们各自被锁在 180 高的框里，长一点就得在小框里
    // 来回拖——读改动最不该有这种二次滚动。
    return ListView(
      padding: const EdgeInsets.fromLTRB(AiSpace.s2, AiSpace.s2, AiSpace.s2, AiSpace.s1),
      children: [
        _block(
          theme,
          scheme,
          label: '现在',
          hint: '当前文件里的内容',
          text: _base.isEmpty ? '（新建文件，当前没有内容）' : _base,
          empty: _base.isEmpty,
        ),
        const SizedBox(height: AiSpace.s2),
        _block(
          theme,
          scheme,
          label: '应用后',
          hint: '确认后写入的内容',
          text: _proposed,
          empty: _proposed.isEmpty,
          accent: true,
        ),
      ],
    );
  }

  Widget _block(
    ThemeData theme,
    ColorScheme scheme, {
    required String label,
    required String hint,
    required String text,
    required bool empty,
    bool accent = false,
  }) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Text(
              label,
              style: theme.textTheme.labelLarge?.copyWith(
                fontWeight: FontWeight.w600,
                color: accent ? scheme.primary : scheme.onSurface,
              ),
            ),
            const SizedBox(width: AiSpace.s1),
            Expanded(
              child: Text(
                hint,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.labelSmall?.copyWith(
                  color: AiTokens.of(context).muted,
                ),
              ),
            ),
          ],
        ),
        const SizedBox(height: AiSpace.half),
        Container(
          width: double.infinity,
          padding: const EdgeInsets.all(AiSpace.snug),
          decoration: BoxDecoration(
            color: accent
                ? scheme.primaryContainer.withValues(alpha: 0.35)
                : scheme.surfaceContainerHighest.withValues(alpha: 0.4),
            borderRadius: BorderRadius.circular(AiRadius.small),
            border: Border.all(
              color: accent ? scheme.primary.withValues(alpha: 0.35) : scheme.outlineVariant,
            ),
          ),
          child: SelectableText(
            text,
            style: theme.textTheme.bodySmall?.copyWith(
              height: 1.6,
              color: empty ? AiTokens.of(context).muted : scheme.onSurface,
              // 改动对比是原文，等宽字体更容易逐行比对。
              fontFamily: 'Menlo',
            ),
          ),
        ),
      ],
    );
  }

  Widget _actionBar(ThemeData theme) {
    return SafeArea(
      top: false,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(AiSpace.s2, AiSpace.s1, AiSpace.s2, AiSpace.s2),
        child: Row(
          children: [
            Expanded(
              child: OutlinedButton(
                onPressed: _busy ? null : _dismiss,
                child: const Text('丢弃'),
              ),
            ),
            const SizedBox(width: AiSpace.s1),
            Expanded(
              flex: 2,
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
      ),
    );
  }
}
