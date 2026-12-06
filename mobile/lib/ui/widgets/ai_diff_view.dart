/// 逐行改动的渲染：一端一套，但**规格只有一个落点**。
///
/// 三件事收在这里：
/// 1. 行级 diff（算法在 `src/text_diff.dart`），输出单栏的行序列；
/// 2. 行样式：新增 / 删除各有底色、左侧竖线、文字色，全部来自 token；
/// 3. 未改动的长段落折叠成「⋯ 未改动 N 行」，让改过的地方在一屏里。
///
/// 为什么不做并排两栏：中文一行信息量大，两栏各占半个屏宽后每行只剩
/// 十来个字，换行位置还不同，眼睛要在两栏之间来回找对应行——这正是
/// 「几乎没法认真对比」的来源。单栏上下排列时，改动的行是**紧挨着的**，
/// 阅读顺序天然就是对比顺序。
library;

import 'package:flutter/material.dart';

import '../../src/text_diff.dart';
import '../ai_theme.dart';

/// 应用后仍然原样保留的一段文本（reflection 的 front matter）。
///
/// 与 [DiffLine] 的区别是：它不参与比较、不带增删语义，只是被摆在那里告诉
/// 用户「这部分不会变」。放进 diff 里会误导——两边一模一样的内容折成一行
/// 「未改动 6 行」，用户反而要去猜那 6 行是什么。
class AiDiffFixedBlock {
  const AiDiffFixedBlock({required this.text, required this.label});

  final String text;

  /// 这块是什么，例如「标题与时间戳」。
  final String label;
}

/// 一段 diff 视图。整块可滚，内部不嵌套滚动。
class AiDiffView extends StatelessWidget {
  const AiDiffView({
    super.key,
    required this.lines,
    this.summary,
    this.maxFoldedRun = 3,
    this.fixedBlock,
  });

  final List<DiffLine> lines;

  /// 头部统计（`+3 / -1`）。传 null 就不显示。
  final DiffSummary? summary;

  /// 连续未改动超过这么多行就折叠。小段落直接铺开，免得满屏都是折叠条。
  final int maxFoldedRun;

  /// 不参与对比、但应用后仍然存在的一段（reflection 的 front matter）。
  ///
  /// 不放进 `lines` 是刻意的：它两边一模一样，放进 diff 只会被折叠成
  /// 「未改动 6 行」，读起来像噪音；改成单独一块灰底并标一句
  /// 「这几行原样保留」，用户才不会以为标题和时间戳要被删掉。
  final AiDiffFixedBlock? fixedBlock;

  @override
  Widget build(BuildContext context) {
    final tokens = AiTokens.of(context);
    final theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (summary != null && !summary!.isEmpty) ...[
          _summaryRow(context, tokens, summary!),
          const SizedBox(height: AiSpace.s1),
        ],
        if (fixedBlock != null) ...[
          _FixedBlockView(block: fixedBlock!),
          const SizedBox(height: AiSpace.s1),
        ],
        ClipRRect(
          borderRadius: BorderRadius.circular(AiRadius.small),
          child: Container(
            decoration: BoxDecoration(
              border: Border.all(color: theme.colorScheme.outlineVariant),
              borderRadius: BorderRadius.circular(AiRadius.small),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: _rows(context, tokens),
            ),
          ),
        ),
        const SizedBox(height: AiSpace.s1),
        _legend(context, tokens),
      ],
    );
  }

  List<Widget> _rows(BuildContext context, AiTokens tokens) {
    final out = <Widget>[];
    var index = 0;
    while (index < lines.length) {
      if (lines[index].isChanged) {
        out.add(_DiffLineRow(line: lines[index]));
        index += 1;
        continue;
      }
      // 收集一段连续的「未改动」。
      final start = index;
      while (index < lines.length && !lines[index].isChanged) {
        index += 1;
      }
      final run = lines.sublist(start, index);
      if (run.length <= maxFoldedRun) {
        for (final line in run) {
          out.add(_DiffLineRow(line: line));
        }
      } else {
        // 开头和结尾各留一行上下文：知道改动发生在哪一段里。
        out.add(_DiffLineRow(line: run.first));
        out.add(_FoldedRun(count: run.length - 2));
        out.add(_DiffLineRow(line: run.last));
      }
    }
    if (out.isEmpty) {
      out.add(const _DiffLineRow(line: DiffLine(DiffLineKind.same, '')));
    }
    return out;
  }

  Widget _summaryRow(BuildContext context, AiTokens tokens, DiffSummary summary) {
    final theme = Theme.of(context);
    final style = theme.textTheme.labelMedium?.copyWith(
      fontFeatures: const [FontFeature.tabularFigures()],
    );
    return Row(
      children: [
        if (summary.added > 0)
          Text(
            '+${summary.added}',
            style: style?.copyWith(
              color: tokens.diffAddText,
              fontWeight: FontWeight.w600,
            ),
          ),
        if (summary.added > 0 && summary.removed > 0)
          const SizedBox(width: AiSpace.s1),
        if (summary.removed > 0)
          Text(
            '−${summary.removed}',
            style: style?.copyWith(
              color: tokens.diffDelText,
              fontWeight: FontWeight.w600,
            ),
          ),
        const SizedBox(width: AiSpace.s1),
        Text(
          '行',
          style: style?.copyWith(color: tokens.muted),
        ),
      ],
    );
  }

  Widget _legend(BuildContext context, AiTokens tokens) {
    final style = Theme.of(context).textTheme.labelSmall?.copyWith(color: tokens.muted);
    return Wrap(
      spacing: AiSpace.snug,
      runSpacing: AiSpace.half,
      children: [
        _legendItem(tokens.diffAddBg, tokens.diffAddLine, '新增', style),
        _legendItem(tokens.diffDelBg, tokens.diffDelLine, '删除', style),
      ],
    );
  }

  Widget _legendItem(Color bg, Color line, String label, TextStyle? style) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          width: 10,
          height: 10,
          decoration: BoxDecoration(
            color: bg,
            border: Border(left: BorderSide(color: line, width: 2)),
            borderRadius: BorderRadius.circular(2),
          ),
        ),
        const SizedBox(width: AiSpace.half),
        Text(label, style: style),
      ],
    );
  }
}

/// 一行。新增 / 删除带底色与左竖线，行号放在左侧固定宽度，
/// 保证所有行的正文从同一列开始——否则逐行扫读时字会左右跳。
class _DiffLineRow extends StatelessWidget {
  const _DiffLineRow({required this.line});

  final DiffLine line;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final tokens = AiTokens.of(context);
    final scheme = theme.colorScheme;

    final Color? background;
    final Color? accent;
    final Color? textColor;
    switch (line.kind) {
      case DiffLineKind.added:
        background = tokens.diffAddBg;
        accent = tokens.diffAddLine;
        textColor = tokens.diffAddText;
      case DiffLineKind.removed:
        background = tokens.diffDelBg;
        accent = tokens.diffDelLine;
        textColor = tokens.diffDelText;
      case DiffLineKind.same:
        background = null;
        accent = null;
        textColor = scheme.onSurfaceVariant;
    }

    return Container(
      decoration: BoxDecoration(
        color: background,
        border: accent == null
            ? null
            : Border(left: BorderSide(color: accent, width: 3)),
      ),
      padding: EdgeInsets.fromLTRB(
        accent == null ? 3 + AiSpace.s1 : AiSpace.s1,
        AiSpace.half,
        AiSpace.snug,
        AiSpace.half,
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 22,
            child: Text(
              '${line.newLine ?? line.oldLine ?? ''}',
              textAlign: TextAlign.right,
              style: theme.textTheme.labelSmall?.copyWith(
                color: tokens.muted,
                fontFeatures: const [FontFeature.tabularFigures()],
              ),
            ),
          ),
          const SizedBox(width: AiSpace.s1),
          Expanded(
            child: SelectableText(
              line.text.isEmpty ? ' ' : line.text,
              style: theme.textTheme.bodySmall?.copyWith(
                height: 1.6,
                color: textColor,
                fontFamily: 'Menlo',
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// 折叠起来的未改动段。
class _FoldedRun extends StatelessWidget {
  const _FoldedRun({required this.count});

  final int count;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final tokens = AiTokens.of(context);
    return Container(
      color: theme.colorScheme.surfaceContainerHighest.withValues(alpha: 0.35),
      padding: const EdgeInsets.symmetric(horizontal: AiSpace.snug, vertical: AiSpace.half),
      child: Text(
        '⋯ 未改动 $count 行',
        style: theme.textTheme.labelSmall?.copyWith(color: tokens.muted),
      ),
    );
  }
}

/// 应用后原样保留的一块（front matter）。灰底、无增删色，标签先说清
/// 「这几行不变」，免得用户把它当成待删除的内容。
class _FixedBlockView extends StatelessWidget {
  const _FixedBlockView({required this.block});

  final AiDiffFixedBlock block;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final tokens = AiTokens.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Icon(Icons.lock_outline, size: 13, color: tokens.muted),
            const SizedBox(width: AiSpace.half),
            Expanded(
              child: Text(
                '${block.label} · 应用后不变',
                style: theme.textTheme.labelSmall?.copyWith(color: tokens.muted),
              ),
            ),
          ],
        ),
        const SizedBox(height: AiSpace.half),
        Container(
          width: double.infinity,
          padding: const EdgeInsets.all(AiSpace.s1),
          decoration: BoxDecoration(
            color: theme.colorScheme.surfaceContainerHighest.withValues(alpha: 0.35),
            borderRadius: BorderRadius.circular(AiRadius.small),
            border: Border.all(color: theme.colorScheme.outlineVariant),
          ),
          child: SelectableText(
            block.text,
            style: theme.textTheme.labelSmall?.copyWith(
              height: 1.5,
              color: tokens.muted,
              fontFamily: 'Menlo',
            ),
          ),
        ),
      ],
    );
  }
}
