import 'package:flutter/material.dart';

import 'ai_theme.dart';

/// 心得列表里的文件夹行。
///
/// 形状和「人物 / 会话」两张首页的卡片一致：`surfaceContainerLow` 白卡、
/// 圆角 14、内边距 12、卡片间距 8（design/03「两种行」一节的卡片行）。
/// 之前这里是裸 InkWell 直接铺在页面底色上，和另外两个首页放在一起像是
/// 两个 App——同一件事（一条可点开的记录）就该是同一种形状。
///
/// 高度仍是 44 左右：文件夹是导航层级，不是内容，一行读得下就够了。
/// 子文件夹不用另起缩进容器，靠左内边距的层级缩进表达从属关系，
/// 卡片宽度保持一致，深几层也不会被挤成一条。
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

  /// 文件夹图标色。暖黄，和主色区分开，又不抢注意力。
  static const folderColor = Color(0xFFE2B23C);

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
        child: Padding(
          // 12 是卡片内边距；每深一层再缩进 16，层级一眼可读。
          padding: EdgeInsets.fromLTRB(12.0 + depth * AiSpace.s2, 12, 10, 12),
          child: Row(
            children: [
              // 展开箭头只占 20 宽；没有子文件夹时留同样宽的空位，让所有
              // 文件夹图标竖直对齐——不齐是最容易被看出「随手拼的」的细节。
              SizedBox(
                width: 20,
                height: 22,
                child: expandable
                    ? InkResponse(
                        radius: 16,
                        onTap: onToggleExpand,
                        child: Icon(
                          expanded ? Icons.keyboard_arrow_down : Icons.keyboard_arrow_right,
                          size: 18,
                          color: scheme.onSurfaceVariant,
                          semanticLabel: expanded ? '折叠' : '展开',
                        ),
                      )
                    : null,
              ),
              const SizedBox(width: 4),
              Icon(Icons.folder, color: folderColor, size: 20),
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
              const SizedBox(width: 8),
              Text(
                '$noteCount',
                style: theme.textTheme.labelSmall?.copyWith(
                  color: tokens.muted,
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
              const SizedBox(width: 2),
              Icon(Icons.chevron_right, size: 18, color: scheme.outline),
            ],
          ),
        ),
      ),
    );
  }
}

/// 心得列表里的笔记行：第一行「标题 + 时间」，第二行正文摘要。
///
/// 和人物卡片同一套排版：标题 `bodyMedium` 500 是唯一的重元素，时间退到
/// `labelSmall` + `muted` + 等宽数字，摘要 `bodySmall` `onSurfaceVariant`。
/// 时间从摘要里拆出来放到右上角，是因为混在摘要里以后，每条的开头都是
/// 一串「今天 / 昨天」，标题反而被推下去，扫读时找不到重点。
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
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 12, 12, 12),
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
                      style: theme.textTheme.bodyMedium?.copyWith(
                        fontWeight: FontWeight.w500,
                        color: scheme.onSurface,
                      ),
                    ),
                  ),
                  if (when.isNotEmpty) ...[
                    const SizedBox(width: 8),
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
