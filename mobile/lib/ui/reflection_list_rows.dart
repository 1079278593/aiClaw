import 'package:flutter/material.dart';

import 'ai_theme.dart';

/// 心得列表里的文件夹行：左「图标 + 名称」，右「笔记数 + ›」。
/// 有子文件夹时行首多一个展开箭头，和右侧的进入箭头区分开。
///
/// 高度压到 44：文件夹是导航层级，不是内容，一行读得下就够了。
/// 以前用默认 ListTile（56 + 上下留白），一屏只放得下五六个文件夹。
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
    return InkWell(
      onTap: onTap,
      onLongPress: onLongPress,
      child: Padding(
        padding: EdgeInsets.only(
          left: AiSpace.s2 + depth * 16,
          right: AiSpace.s2,
          top: 10,
          bottom: 10,
        ),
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
                  color: scheme.onSurface,
                ),
              ),
            ),
            const SizedBox(width: 8),
            Text(
              '$noteCount',
              style: theme.textTheme.labelSmall?.copyWith(
                color: AiTokens.of(context).muted,
                fontFeatures: const [FontFeature.tabularFigures()],
              ),
            ),
            Icon(Icons.chevron_right, size: 18, color: scheme.outline),
          ],
        ),
      ),
    );
  }
}

/// 心得列表里的笔记行：标题一行，下面小字「时间 + 正文摘要」，只占一行。
///
/// 不用 ListTile 的 subtitle：它会给两行文字配上过松的行距，一屏少放两条。
class ReflectionNoteRow extends StatelessWidget {
  const ReflectionNoteRow({
    super.key,
    required this.title,
    required this.preview,
    required this.onTap,
    this.onLongPress,
  });

  final String title;
  final String preview;
  final VoidCallback onTap;
  final VoidCallback? onLongPress;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return InkWell(
      onTap: onTap,
      onLongPress: onLongPress,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: AiSpace.s2, vertical: 10),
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
            const SizedBox(height: 2),
            Text(
              preview,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.labelSmall?.copyWith(
                color: AiTokens.of(context).muted,
                height: 1.4,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
