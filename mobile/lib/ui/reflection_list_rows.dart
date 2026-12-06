import 'package:flutter/material.dart';

import 'ai_theme.dart';

/// 心得列表里的文件夹行。
///
/// 形状和「人物 / 会话 / 文档」几张首页的卡片一致：`surfaceContainerLow` 白卡、
/// 圆角 14、内边距 12、卡片间距 8（`AiCardRow`）。
///
/// 左侧第一个元素**就是文件夹图标**，它落在页面 16 + 卡片 12 = 28 的位置，
/// 和人物卡片的头像、会话卡片的标题左边缘对齐。展开箭头挪到右侧、数量之后：
/// 原来它在最左边占掉 20 宽 + 4 间隙，图标被推到 52，看着比别的列表多缩进一截。
class ReflectionFolderRow extends StatelessWidget {
  const ReflectionFolderRow({
    super.key,
    required this.name,
    required this.noteCount,
    required this.onTap,
    this.onLongPress,
    this.depth = 0,
    this.expandable = false,
    this.expanded = false,
    this.onToggleExpand,
  });

  final String name;
  final int noteCount;
  final VoidCallback onTap;
  final VoidCallback? onLongPress;
  final int depth;
  final bool expandable;
  final bool expanded;
  final VoidCallback? onToggleExpand;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final tokens = AiTokens.of(context);
    return Material(
      color: scheme.surfaceContainerLow,
      borderRadius: BorderRadius.circular(AiRadius.card),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        onLongPress: onLongPress,
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: AiCardRow.minHeight),
          child: Padding(
            // 12 是卡片内边距；每深一层再缩进 16，层级一眼可读。
            padding: EdgeInsets.fromLTRB(12.0 + depth * AiSpace.s2, AiSpace.snug, AiSpace.s1, AiSpace.snug),
            child: Row(
              children: [
                // 线条风格，和其它列表的图标一套；不要用填充的黄色文件夹，
                // 那是一块整色，比周围的线条重得多。
                Icon(Icons.folder_outlined, color: scheme.onSurfaceVariant, size: 20),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.bodyMedium?.copyWith(
                      fontWeight: FontWeight.w500,
                      color: scheme.onSurface,
                    ),
                  ),
                ),
                const SizedBox(width: AiSpace.s1),
                Text(
                  '$noteCount',
                  style: theme.textTheme.labelSmall?.copyWith(
                    color: tokens.muted,
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
                // 展开只占了 24 宽：没有子文件夹时不画箭头，也不留空位——
                // 留空位正是「图标被推远」的那半个原因。
                if (expandable)
                  SizedBox(
                    width: 24,
                    height: 24,
                    child: InkResponse(
                      radius: 14,
                      onTap: onToggleExpand,
                      child: Icon(
                        expanded ? Icons.keyboard_arrow_down : Icons.keyboard_arrow_right,
                        size: 18,
                        color: scheme.onSurfaceVariant,
                        semanticLabel: expanded ? '折叠' : '展开',
                      ),
                    ),
                  ),
                const SizedBox(width: 2),
                Icon(Icons.chevron_right, size: 18, color: scheme.outline),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// 心得列表里的笔记行：第一行「标题 + 时间」，第二行正文摘要。
///
/// 和人物卡片同一套排版：标题是唯一的重元素，时间退到 `labelSmall` + `muted` +
/// 等宽数字，摘要 `bodySmall` `onSurfaceVariant`。
/// 时间从摘要里拆出来放到右上角，是因为混在摘要里以后，每条的开头都是
/// 一串「今天 / 昨天」，标题反而被推下去，扫读时找不到重点。
///
/// 标题用 `titleSmall`（14 / w600）而不是 `bodyMedium`（15 / w500）：
/// 心得进去以后是**读一篇**文章，列表上这两行就是「标题 / 正文开头」。
/// 两行字号只差 2 且都是常规字重时，读起来像一段被折断的长文；
/// 标题加重、加粗、加一点字距，才有「标题 → 摘录」的层级。
class ReflectionNoteRow extends StatelessWidget {
  const ReflectionNoteRow({
    super.key,
    required this.title,
    required this.preview,
    required this.onTap,
    this.when = '',
    this.onLongPress,
  });

  final String title;
  final String preview;

  /// 已经排好版的时间文字（「今天 14:24」这类）。空字符串表示不显示。
  final String when;
  final VoidCallback onTap;
  final VoidCallback? onLongPress;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final tokens = AiTokens.of(context);
    return Material(
      color: scheme.surfaceContainerLow,
      borderRadius: BorderRadius.circular(AiRadius.card),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        onLongPress: onLongPress,
        child: AiCardRow.frame(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(
                      title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.titleSmall?.copyWith(
                        // 标题比摘要大一档、重两档：两行的层级靠这个拉开。
                        fontWeight: FontWeight.w600,
                        color: scheme.onSurface,
                        height: 1.35,
                      ),
                    ),
                  ),
                  if (when.isNotEmpty) ...[
                    const SizedBox(width: AiSpace.s1),
                    Text(
                      when,
                      style: theme.textTheme.labelSmall?.copyWith(
                        color: tokens.muted,
                        fontFeatures: const [FontFeature.tabularFigures()],
                      ),
                    ),
                  ],
                ],
              ),
              const SizedBox(height: 3),
              Text(
                preview,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: scheme.onSurfaceVariant,
                  height: 1.35,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
