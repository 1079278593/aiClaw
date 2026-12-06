import 'package:aiclaw_mobile/src/app_controller.dart';
import 'package:aiclaw_mobile/src/text_diff.dart';
import 'package:aiclaw_mobile/ui/ai_theme.dart';
import 'package:aiclaw_mobile/ui/widgets/ai_diff_view.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

Future<void> _pump(WidgetTester tester, List<DiffLine> lines, {String themeId = 'light'}) async {
  SharedPreferences.setMockInitialValues({});
  final controller = AppController()..themeId = themeId;
  tester.view.physicalSize = const Size(400, 900);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  await tester.pumpWidget(MaterialApp(
    theme: aiTheme(controller),
    home: Scaffold(
      body: SingleChildScrollView(
        child: AiDiffView(lines: lines, summary: summarizeDiff(lines)),
      ),
    ),
  ));
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('新增与删除各自成行，数量与统计一致', (tester) async {
    final lines = diffLines('甲\n乙\n丙\n', '甲\n乙改\n新增\n丙\n');
    final summary = summarizeDiff(lines);
    await _pump(tester, lines);
    final tokens = AiTokens.of(tester.element(find.byType(AiDiffView)));

    // 按文字颜色数行：图例是 10×10 的色块，不带 SelectableText，不会混进来。
    final colors = tester
        .widgetList<SelectableText>(find.byType(SelectableText))
        .map((t) => t.style?.color)
        .toList();
    expect(colors.where((c) => c == tokens.diffAddText).length, summary.added);
    expect(colors.where((c) => c == tokens.diffDelText).length, summary.removed);
    expect(summary.added, greaterThan(0));
    expect(summary.removed, greaterThan(0));
    // 增删的底色必须是两个不同的颜色，不是同一种「已改动」的灰。
    expect(tokens.diffAddBg, isNot(tokens.diffDelBg));
  });

  testWidgets('改动内容原样显示，没有丢字', (tester) async {
    final lines = diffLines('甲\n乙\n', '甲\n乙改\n');
    await _pump(tester, lines);
    expect(find.text('乙'), findsOneWidget, reason: '删掉的原文要看得见');
    expect(find.text('乙改'), findsOneWidget, reason: '写入的新文要看得见');
    expect(find.text('甲'), findsOneWidget, reason: '未改动的行在单栏里只出现一次——这正是并排两栏做不到的');
  });

  testWidgets('长段未改动会折叠，改动的几行保持可见', (tester) async {
    final base = List.generate(20, (i) => '第 $i 行').join('\n');
    final next = base.replaceFirst('第 10 行', '第 10 行（改过）');
    final lines = diffLines(base, next);

    await _pump(tester, lines);

    // 改动前后各有一段未改动，各自折起来，而不是铺满 20 行。
    expect(find.textContaining('未改动'), findsNWidgets(2));
    expect(find.textContaining('第 10 行（改过）'), findsOneWidget);
    // 折叠掉的行不在界面上。
    expect(find.text('第 5 行'), findsNothing);
  });

  testWidgets('窄屏下不溢出', (tester) async {
    final long = '这是一行很长的中文内容，用来验证在窄屏下会不会溢出。' * 4;
    final lines = diffLines('短\n$long\n', '$long（改）\n');
    tester.view.physicalSize = const Size(320, 800);
    tester.view.devicePixelRatio = 1;
    SharedPreferences.setMockInitialValues({});
    final controller = AppController()..themeId = 'light';
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(MaterialApp(
      theme: aiTheme(controller),
      home: Scaffold(
        body: SingleChildScrollView(
          child: AiDiffView(lines: lines, summary: summarizeDiff(lines)),
        ),
      ),
    ));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });

  testWidgets('三套主题都有 diff 配色，且新增/删除不互相串色', (tester) async {
    for (final id in const ['light', 'daylight', 'monochrome']) {
      final controller = AppController()..themeId = id;
      final tokens = aiTheme(controller).extension<AiTokens>()!;
      expect(tokens.diffAddBg, isNot(tokens.diffDelBg), reason: '$id: 增删底色必须不同');
      expect(tokens.diffAddText, isNot(tokens.diffDelText), reason: '$id: 增删字色必须不同');
      expect(tokens.diffAddLine, isNot(tokens.diffDelLine), reason: '$id: 增删竖线必须不同');
      // 行底色不能和字色同一档，否则整块糊在一起。
      expect(tokens.diffAddBg, isNot(tokens.diffAddText), reason: id);
      expect(tokens.diffDelBg, isNot(tokens.diffDelText), reason: id);
    }
  });
}
