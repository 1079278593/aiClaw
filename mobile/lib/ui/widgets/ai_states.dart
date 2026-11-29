/// 空 / 错 / 载三种「没有正常内容」的页面，都在这里，只此一套。
///
/// design/04 规定空状态必须是三行结构：淡色图标底 + 标题 + 一句下一步。
/// 以前每个页面自己拼 `Center(child: Text('还没有对话'))`，八处八种样子，
/// 有的居中有的靠上，有的说下一步有的不说。统一收成这里的三个组件。
library;

import 'package:flutter/material.dart';

import '../ai_theme.dart';

/// 淡色圆底图标。空状态和错误状态共用，保证「没有内容」的视觉一致。
class AiStateIcon extends StatelessWidget {
  const AiStateIcon({super.key, required this.icon, this.danger = false});

  final IconData icon;
  final bool danger;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      width: 56,
      height: 56,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        // 错误用浅红底，其余用次级色块。不要整块纯红（design/01 一·3）。
        color: danger ? scheme.errorContainer : scheme.surfaceContainerHighest,
        shape: BoxShape.circle,
      ),
      child: Icon(
        icon,
        size: 26,
        color: danger ? scheme.onErrorContainer : scheme.onSurfaceVariant,
      ),
    );
  }
}

/// 空状态：这一屏还没有内容。
///
/// 三行：图标、标题（发生了什么）、详情（下一步做什么）。
/// **不要只留一句「暂无」**，也不要在没有下一步时造一个假按钮。
class AiEmptyState extends StatelessWidget {
  const AiEmptyState({
    super.key,
    required this.icon,
    required this.title,
    this.detail,
    this.action,
    this.padding = const EdgeInsets.symmetric(horizontal: AiSpace.s4),
  });

  final IconData icon;
  final String title;
  final String? detail;

  /// 真正的下一步动作。没有就传 null，不要放一个点了没反应的按钮。
  final Widget? action;
  final EdgeInsets padding;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Center(
      child: Padding(
        padding: padding,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            AiStateIcon(icon: icon),
            const SizedBox(height: AiSpace.s2),
            Text(
              title,
              textAlign: TextAlign.center,
              style: theme.textTheme.titleSmall?.copyWith(
                fontWeight: FontWeight.w600,
                color: theme.colorScheme.onSurface,
              ),
            ),
            if (detail != null && detail!.isNotEmpty) ...[
              const SizedBox(height: AiSpace.s1),
              Text(
                detail!,
                textAlign: TextAlign.center,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: AiTokens.of(context).muted,
                  height: 1.5,
                ),
              ),
            ],
            if (action != null) ...[
              const SizedBox(height: AiSpace.s2),
              action!,
            ],
          ],
        ),
      ),
    );
  }
}

/// 错误状态：这一屏读不到内容。
///
/// 和空状态同一套结构，只把图标底换成危险色。**必须回答两件事**：
/// 哪里错了（[message]）、接下来能做什么（[onRetry] 或 [detail]）。
/// 不要把 `error.message` 之外的原始异常直接丢给用户。
class AiErrorState extends StatelessWidget {
  const AiErrorState({
    super.key,
    required this.message,
    this.title = '没能读到内容',
    this.onRetry,
    this.retryLabel = '重试',
  });

  final String message;
  final String title;
  final VoidCallback? onRetry;
  final String retryLabel;

  @override
  Widget build(BuildContext context) {
    return AiEmptyState(
      icon: Icons.cloud_off_outlined,
      title: title,
      detail: message,
      action: onRetry == null
          ? null
          : FilledButton.tonal(onPressed: onRetry, child: Text(retryLabel)),
    );
  }
}

/// 整页加载：居中一个细圈，可带一句话。
///
/// design/04：整页第一次出现更该用骨架，但骨架要为每种内容单独画形状。
/// 这里只给「形状未知」的通用场合；列表类页面自己画骨架更合适。
class AiLoading extends StatelessWidget {
  const AiLoading({super.key, this.label});

  final String? label;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          const SizedBox(
            width: 22,
            height: 22,
            child: CircularProgressIndicator(strokeWidth: 2),
          ),
          if (label != null) ...[
            const SizedBox(height: AiSpace.s1),
            Text(
              label!,
              style: theme.textTheme.bodySmall?.copyWith(
                color: AiTokens.of(context).muted,
              ),
            ),
          ],
        ],
      ),
    );
  }
}

/// 把空 / 错状态放进可下拉刷新的容器里。
///
/// `RefreshIndicator` 要求子节点可滚动，否则下拉手势收不到。空状态本来
/// 不占一屏，包成 `ListView` 才能刷新——但直接 `Center` 包 `ListView`
/// 会让内容贴顶，所以这里给一段起始留白。
class AiScrollableState extends StatelessWidget {
  const AiScrollableState({
    super.key,
    required this.child,
    this.onRefresh,
    this.topGap = 88,
  });

  final Widget child;
  final Future<void> Function()? onRefresh;
  final double topGap;

  @override
  Widget build(BuildContext context) {
    final list = ListView(
      physics: const AlwaysScrollableScrollPhysics(),
      children: [SizedBox(height: topGap), child],
    );
    if (onRefresh == null) return list;
    return RefreshIndicator(onRefresh: onRefresh!, child: list);
  }
}
