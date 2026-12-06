/// 对话 cell（气泡）的**唯一**规格来源。
///
/// 聊天、人物-对话、心得对话共用一份气泡：圆角、内边距、最大宽度、底色、
/// 动作区都在这里。以前这三处各写各的，改一次间距要改三个文件；
/// 更麻烦的是「气泡里能不能放按钮」这件事——每个页面的回答长得一样，
/// 但只有心得对话的回答带「应用」这个下一步动作，于是开始出现
/// 「有的回答下面有按钮、有的没有」的分叉，而入口还藏在右上角的「⋯」里。
///
/// 现在气泡只有一种外壳，动作是外壳的**一个槽位**（`trailing`）：
/// 说话人、页面都不影响动作区的长相，只看这一轮有没有可执行的下一步。
library;

import 'package:flutter/material.dart';

import '../src/chat_models.dart';
import 'ai_theme.dart';

/// 气泡几何。所有数值都在这里，页面不要写裸值。
abstract final class AiChatCell {
  /// 气泡最多占屏宽的比例。留出的那一截是「对方还没说完」的呼吸空间。
  static const maxWidthFactor = 0.86;

  /// 气泡之间的间距。
  static const gap = AiSpace.s1;

  /// 内边距。上下 8 而不是 4：带按钮、带图片的气泡贴太紧会显得被裁过。
  static const padding =
      EdgeInsets.fromLTRB(AiSpace.snug, AiSpace.s1, AiSpace.snug, AiSpace.s1);

  /// 正文行高。
  static const textHeight = 1.55;

  /// 正文与动作区之间的间距。
  static const actionGap = AiSpace.half;

  /// 靠说话人那一侧的角收小：聊天界面里唯一需要「朝向」的地方。
  static BorderRadius radiusOf({required bool mine}) => BorderRadius.only(
        topLeft: const Radius.circular(AiRadius.card),
        topRight: const Radius.circular(AiRadius.card),
        bottomLeft: Radius.circular(mine ? AiRadius.card : AiRadius.small),
        bottomRight: Radius.circular(mine ? AiRadius.small : AiRadius.card),
      );

  /// 外壳。`trailing` 是动作槽位：排在正文与过程之后、靠左，
  /// 和正文同一列，不是浮在卡片角上的图标。
  static Widget frame({
    required BuildContext context,
    required bool mine,
    required Widget child,
    Widget? trailing,
    VoidCallback? onLongPress,
  }) {
    final scheme = Theme.of(context).colorScheme;
    return Align(
      alignment: mine ? Alignment.centerRight : Alignment.centerLeft,
      child: GestureDetector(
        onLongPress: onLongPress,
        child: Container(
          margin: const EdgeInsets.only(bottom: gap),
          padding: padding,
          constraints: BoxConstraints(
            maxWidth: MediaQuery.sizeOf(context).width * maxWidthFactor,
          ),
          decoration: BoxDecoration(
            // 自己：浅主色；对方：卡片白。两者和页面底色都拉开一档。
            color: mine ? scheme.primaryContainer : scheme.surfaceContainerLow,
            borderRadius: radiusOf(mine: mine),
            border: mine ? null : Border.all(color: scheme.outlineVariant),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              child,
              if (trailing != null) ...[
                const SizedBox(height: actionGap),
                trailing,
              ],
            ],
          ),
        ),
      ),
    );
  }

  /// 气泡里的「这是哪一篇」链接。
  ///
  /// 回答改的是某一篇具体的文章，但气泡上原来只有一颗「查看改动」，用户得先
  /// 点开对比、再退出、再回文件夹才能读到原文——而这一篇的路径明明在手上。
  ///
  /// 做成 chip（浅底 + 图标 + 小字）而不是普通链接文字：它是**元信息**，
  /// 不是这一轮回答的下一步动作（那个是下面的按钮），两件事在视觉上要能分开。
  /// 底色取 `surfaceContainerHighest`，比自己气泡的 `surfaceContainerLow`
  /// 深一档，压在气泡里才读得出是「一块」，不是正文。
  static Widget docLink({
    required BuildContext context,
    required String label,
    required VoidCallback? onTap,
    String? note,
  }) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final muted = AiTokens.of(context).muted;
    final radius = BorderRadius.circular(AiRadius.small);
    return Material(
      color: scheme.surfaceContainerHighest,
      borderRadius: radius,
      child: InkWell(
        onTap: onTap,
        borderRadius: radius,
        child: Padding(
          padding: const EdgeInsets.symmetric(
            horizontal: AiSpace.s1,
            vertical: AiSpace.half,
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.description_outlined, size: AiFont.icon, color: muted),
              const SizedBox(width: AiSpace.half),
              Flexible(
                child: Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.labelSmall?.copyWith(
                    color: scheme.onSurfaceVariant,
                  ),
                ),
              ),
              // 应用/丢弃之后这一条就没有下一步了，但「结果是什么」得留在原地，
              // 否则一颗按钮消失、用户不确定自己是点了还是没点。
              if (note != null && note.isNotEmpty) ...[
                const SizedBox(width: AiSpace.half),
                Text(
                  '· $note',
                  style: theme.textTheme.labelSmall?.copyWith(color: muted),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }

  /// 气泡里的次级动作按钮。
  ///
  /// 用 tonal 而不是主按钮：一屏里可能有多个回答各带一个「应用」，
  /// 全用主色会让「这一屏唯一的提交动作」失去含义（design/03 按钮一节）。
  static Widget action({
    required BuildContext context,
    required String label,
    required VoidCallback? onPressed,
    bool busy = false,
    String? note,
  }) {
    final theme = Theme.of(context);
    final muted = AiTokens.of(context).muted;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        FilledButton.tonal(
          onPressed: busy ? null : onPressed,
          style: FilledButton.styleFrom(
            minimumSize: const Size(0, 32),
            padding: const EdgeInsets.symmetric(horizontal: AiSpace.snug),
            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            textStyle: theme.textTheme.labelLarge,
          ),
          child: busy
              ? const SizedBox(
                  width: 14,
                  height: 14,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : Text(label),
        ),
        if (note != null && note.isNotEmpty) ...[
          const SizedBox(width: AiSpace.s1),
          Flexible(
            child: Text(
              note,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.labelSmall?.copyWith(color: muted),
            ),
          ),
        ],
      ],
    );
  }
}

/// 一条回答里可执行的「下一步」：目前只有一种——应用一条待应用提案。
class PendingRef {
  const PendingRef({
    required this.id,
    required this.target,
    required this.changeType,
  });

  final String id;
  final String target;

  /// `create` / `update`，用来写「新建」还是「修改」。
  final String changeType;

  String get label => changeType == 'create' ? '新建' : '修改';
}

/// `propose_change` 的返回里带了提案 id：
/// `已创建提案 20261206T023512-ab3（create reflections/认知/某篇.md），等待…`。
///
/// 从文本里解析而不是给 `toolResult` 加字段：事件形状是公开契约，
/// 前端多要一个字段就要动协议；而这句话本来就写在里面给模型看。
final _proposalRe =
    RegExp(r'已创建提案\s+([A-Za-z0-9-]+)（(create|update)\s+([^）\n]+)）');

/// 这一条回答里提出的、还没被应用过的改动。
List<PendingRef> proposalsInMessage(DisplayMessage message) {
  final refs = <PendingRef>[];
  for (final tool in message.tools) {
    final result = tool.result;
    if (result == null || result.isEmpty) continue;
    for (final match in _proposalRe.allMatches(result)) {
      refs.add(PendingRef(
        id: match.group(1)!,
        changeType: match.group(2)!,
        target: match.group(3)!.trim(),
      ));
    }
  }
  return refs;
}
