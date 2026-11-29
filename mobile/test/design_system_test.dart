import 'dart:math' as math;

import 'package:aiclaw_mobile/src/app_controller.dart';
import 'package:aiclaw_mobile/ui/ai_theme.dart';
import 'package:aiclaw_mobile/ui/widgets/ai_states.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 这一组测试盯的不是某个页面，而是**「所有页面共用一套规则」这件事本身**。
///
/// 以前每个页面各写一套空态、错误态、圆角和字号，改一处不会带动别处。
/// 这些断言一旦失败，说明有人又回到了「就地拼一个 Center(child: Text())」
/// 的老路，或者把 token 换成了裸数值。
Widget _wrap(Widget child) => MaterialApp(
      theme: aiTheme(AppController()),
      home: Scaffold(body: child),
    );

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  group('空状态是三行结构', () {
    testWidgets('图标、标题、下一步说明都在', (tester) async {
      await tester.pumpWidget(_wrap(
        const AiEmptyState(
          icon: Icons.chat_bubble_outline,
          title: '还没有会话',
          detail: '点右上角新建一条。',
        ),
      ));

      expect(find.byIcon(Icons.chat_bubble_outline), findsOneWidget);
      expect(find.text('还没有会话'), findsOneWidget);
      expect(find.text('点右上角新建一条。'), findsOneWidget);

      // 图标在最上、标题居中、说明在标题下方——不是三行随便堆在一起。
      final iconY = tester.getCenter(find.byIcon(Icons.chat_bubble_outline)).dy;
      final titleY = tester.getCenter(find.text('还没有会话')).dy;
      final detailY = tester.getCenter(find.text('点右上角新建一条。')).dy;
      expect(iconY, lessThan(titleY));
      expect(titleY, lessThan(detailY));
    });

    testWidgets('没有下一步时不造假按钮', (tester) async {
      await tester.pumpWidget(_wrap(
        const AiEmptyState(icon: Icons.inbox_outlined, title: '空'),
      ));
      expect(find.byType(ButtonStyleButton), findsNothing);
    });

    testWidgets('给了动作才出现按钮', (tester) async {
      await tester.pumpWidget(_wrap(
        AiEmptyState(
          icon: Icons.inbox_outlined,
          title: '空',
          action: FilledButton(onPressed: () {}, child: const Text('新建')),
        ),
      ));
      expect(find.widgetWithText(FilledButton, '新建'), findsOneWidget);
    });

    testWidgets('错误态复用同一套结构，并给出重试', (tester) async {
      await tester.pumpWidget(_wrap(
        AiErrorState(message: '没连上服务', onRetry: () {}),
      ));
      expect(find.byIcon(Icons.cloud_off_outlined), findsOneWidget);
      expect(find.text('没连上服务'), findsOneWidget);
      expect(find.text('重试'), findsOneWidget);
    });

    testWidgets('错误态没有重试手段时不放按钮', (tester) async {
      await tester.pumpWidget(_wrap(const AiErrorState(message: '没连上服务')));
      expect(find.text('重试'), findsNothing);
    });
  });

  testWidgets('可刷新的空态仍然能下拉（内容在可滚容器里）', (tester) async {
    var refreshed = 0;
    await tester.pumpWidget(_wrap(
      AiScrollableState(
        onRefresh: () async => refreshed += 1,
        child: const AiEmptyState(icon: Icons.inbox_outlined, title: '空'),
      ),
    ));
    expect(find.byType(ListView), findsOneWidget);
    await tester.fling(find.byType(ListView), const Offset(0, 300), 1000);
    await tester.pumpAndSettle();
    expect(refreshed, 1);
  });

  group('主题默认值（组件不必各自写样式）', () {
    ThemeData theme() => aiTheme(AppController());

    test('卡片无阴影、白底、圆角取 token', () {
      final card = theme().cardTheme;
      expect(card.elevation, 0, reason: '默认卡片不该带阴影');
      expect(card.color, isNotNull);
      final shape = card.shape! as RoundedRectangleBorder;
      expect(shape.borderRadius, BorderRadius.circular(AiRadius.card));
    });

    test('分割线用最浅一档，不是正文色', () {
      final scheme = theme().colorScheme;
      expect(theme().dividerTheme.color, scheme.outlineVariant);
      expect(theme().dividerTheme.color, isNot(scheme.outline));
    });

    test('普通输入框有描边，聚焦态加粗', () {
      final input = theme().inputDecorationTheme;
      expect(input.enabledBorder, isA<OutlineInputBorder>());
      expect(input.focusedBorder, isA<OutlineInputBorder>());
      expect((input.focusedBorder! as OutlineInputBorder).borderSide.width,
          greaterThan((input.enabledBorder! as OutlineInputBorder).borderSide.width));
    });

    test('无边框输入框三态都是空边框（不会被主题盖出框）', () {
      final d = aiBorderlessInput(hintText: '正文');
      for (final border in [d.border, d.enabledBorder, d.focusedBorder, d.disabledBorder]) {
        expect(border, InputBorder.none);
      }
    });

    test('AppBar 与页面同色、滚动不加 tint', () {
      final bar = theme().appBarTheme;
      expect(bar.backgroundColor, theme().colorScheme.surface);
      expect(bar.scrolledUnderElevation, 0);
      expect(bar.surfaceTintColor, Colors.transparent);
    });

    test('底栏选中态用次级容器色，不用整块主色', () {
      final nav = theme().navigationBarTheme;
      final scheme = theme().colorScheme;
      expect(nav.indicatorColor, scheme.secondaryContainer);
      expect(nav.indicatorColor, isNot(scheme.primary));
    });

    test('圆角与间距都来自 token', () {
      // 四档圆角递增，不会出现「小元素比卡片还圆」。
      expect(AiRadius.small, lessThan(AiRadius.button));
      expect(AiRadius.button, lessThan(AiRadius.card));
      expect(AiRadius.card, lessThan(AiRadius.sheet));
      // 间距是 8 的整数倍。
      for (final space in [AiSpace.s1, AiSpace.s2, AiSpace.s3, AiSpace.s4]) {
        expect(space % AiSpace.s1, 0);
      }
    });

    test('辅助文字有独立的浅色（不和正文抢）', () {
      final scheme = theme().colorScheme;
      final tokens = theme().extension<AiTokens>()!;
      expect(tokens.muted, isNot(scheme.onSurface));
      expect(tokens.muted, isNot(scheme.outline), reason: 'outline 是边框色，不该拿来写字');
    });

    test('正文行高落在可读区间', () {
      expect(AiTokens.bodyHeight, inInclusiveRange(1.5, 1.7));
    });
  });

  testWidgets('三套主题都能建出来，且各角色不互相串色', (tester) async {
    for (final id in const ['light', 'daylight', 'monochrome']) {
      final controller = AppController()..themeId = id;
      final t = aiTheme(controller);
      final s = t.colorScheme;
      expect(s.surfaceContainerLow, isNot(s.surface), reason: '$id: 卡片应与页面底色分开');
      expect(s.outlineVariant, isNot(s.onSurface), reason: '$id: 分割线不该是正文色');
      expect(s.onSurfaceVariant, isNot(s.onSurface), reason: '$id: 次级文字应更浅');
      expect(t.extension<AiTokens>(), isNotNull, reason: '$id: 缺 AiTokens');
    }
  });

  // 下面这组是「算出来的」断言，不是看着像就行。
  //
  // 起因：墨灰主题原来五档灰从 #202020 挤到 #323232，相邻亮度差最小 0.0023，
  // 卡片和页面底色糊成一块；同时三套主题的 muted 文字对比度只有 2.5~4.0，
  // 时间戳、说明行这类小字在真机上几乎读不出来。肉眼在显示器上调色很容易
  // 放过这种问题，所以用 WCAG 的公式把它钉死。
  group('配色对比度', () {
    /// WCAG 相对亮度。
    double luminance(Color c) {
      double channel(double v) =>
          v <= 0.03928 ? v / 12.92 : math.pow((v + 0.055) / 1.055, 2.4).toDouble();
      return 0.2126 * channel(c.r) + 0.7152 * channel(c.g) + 0.0722 * channel(c.b);
    }

    double contrast(Color a, Color b) {
      final la = luminance(a);
      final lb = luminance(b);
      final hi = math.max(la, lb);
      final lo = math.min(la, lb);
      return (hi + 0.05) / (lo + 0.05);
    }

    /// 页面里最亮的那层容器。文字必须压在这一层上也能读，
    /// 只按 surface 算会放过「卡片上的小字看不清」。
    Color brightest(ColorScheme s) {
      final levels = [
        s.surface,
        s.surfaceContainerLowest,
        s.surfaceContainerLow,
        s.surfaceContainer,
        s.surfaceContainerHigh,
        s.surfaceContainerHighest,
      ];
      levels.sort((a, b) => luminance(a).compareTo(luminance(b)));
      return levels.last;
    }

    testWidgets('辅助文字在最亮容器上也达到 4.5:1', (tester) async {
      for (final id in const ['light', 'daylight', 'monochrome']) {
        final controller = AppController()..themeId = id;
        final t = aiTheme(controller);
        final scheme = t.colorScheme;
        final muted = t.extension<AiTokens>()!.muted;
        final ratio = contrast(muted, brightest(scheme));
        expect(ratio, greaterThanOrEqualTo(4.5),
            reason: '$id: muted 压在 ${brightest(scheme)} 上只有 ${ratio.toStringAsFixed(2)}:1');
      }
    });

    testWidgets('正文与次级文字都够清楚', (tester) async {
      for (final id in const ['light', 'daylight', 'monochrome']) {
        final controller = AppController()..themeId = id;
        final scheme = aiTheme(controller).colorScheme;
        final bg = brightest(scheme);
        expect(contrast(scheme.onSurface, bg), greaterThanOrEqualTo(7),
            reason: '$id: 正文应达到 AAA');
        expect(contrast(scheme.onSurfaceVariant, bg), greaterThanOrEqualTo(4.5),
            reason: '$id: 次级文字应达到 AA');
      }
    });

    testWidgets('暗色五档层级分得开，不会糊成一块', (tester) async {
      final controller = AppController()..themeId = 'monochrome';
      final s = aiTheme(controller).colorScheme;
      final ramp = [
        s.surfaceContainerLowest,
        s.surface,
        s.surfaceContainerLow,
        s.surfaceContainer,
        s.surfaceContainerHigh,
        s.surfaceContainerHighest,
      ];
      // 相邻两档至少要差 1.05 倍：低于这个值，在暗色里就是同一个色。
      for (var i = 0; i < ramp.length - 1; i++) {
        final ratio = contrast(ramp[i], ramp[i + 1]);
        expect(ratio, greaterThanOrEqualTo(1.05),
            reason: '第 $i 档和下一档只差 ${ratio.toStringAsFixed(3)}，太接近');
      }
      // 也不能拉太开，否则卡片像浮在另一块板子上。
      expect(contrast(ramp.first, ramp.last), lessThan(1.8));
    });

    testWidgets('选中态能和卡片区分开', (tester) async {
      final controller = AppController()..themeId = 'monochrome';
      final s = aiTheme(controller).colorScheme;
      // segment / 列表选中项用 primaryContainer，压在卡片色上必须看得出来。
      expect(contrast(s.primaryContainer, s.surfaceContainerLow), greaterThan(1.15));
    });

    testWidgets('分割线在页面底色上看得见', (tester) async {
      final controller = AppController()..themeId = 'monochrome';
      final s = aiTheme(controller).colorScheme;
      expect(contrast(s.outline, s.surface), greaterThan(2.5),
          reason: 'outline 用来分栏、画选中框，太浅等于没有');
      expect(contrast(s.outlineVariant, s.surface), greaterThan(1.4),
          reason: 'outlineVariant 是装饰线，但也不能完全看不见');
    });
  });
}
