import 'package:aiclaw_mobile/src/api_client.dart';
import 'package:aiclaw_mobile/src/app_controller.dart';
import 'package:aiclaw_mobile/ui/ai_theme.dart';
import 'package:aiclaw_mobile/ui/pending_review_sheet.dart';
import 'package:aiclaw_mobile/ui/widgets/ai_diff_view.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 只回答提案详情与角标。
class _Api extends ApiClient {
  _Api({this.base = '原来的正文', this.frontMatter = ''});

  final String base;
  final String frontMatter;
  String? applied;

  @override
  Future<Map<String, Object?>> getJson(Uri uri, {String token = ''}) async {
    if (uri.path.endsWith('/api/pending/p1')) {
      return {
        'meta': {'id': 'p1', 'summary': '把结尾改得更短', 'changeType': 'update'},
        'base': base,
        'proposed': '改过的正文',
        'frontMatter': frontMatter,
      };
    }
    if (uri.path.endsWith('/api/pending')) {
      return {'items': const [], 'badge': 1};
    }
    return const {};
  }

  @override
  Future<Map<String, Object?>> sendJson(
    String method,
    Uri uri, {
    String token = '',
    Map<String, Object?>? body,
  }) async {
    if (uri.path.endsWith('/apply')) {
      applied = 'p1';
      return {'ok': true, 'status': 'applied', 'indexSynced': true};
    }
    return const {};
  }
}

Future<_Api> _open(WidgetTester tester) async {
  SharedPreferences.setMockInitialValues({});
  final api = _Api();
  final controller = AppController(api: api)
    ..baseUrl = 'http://x'
    ..token = 't';
  tester.view.physicalSize = const Size(400, 900);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);

  await tester.pumpWidget(MaterialApp(
    theme: aiTheme(controller),
    home: Builder(
      builder: (context) => Scaffold(
        body: Center(
          child: TextButton(
            onPressed: () => showPendingReview(
              context,
              controller,
              id: 'p1',
              target: 'reflections/认知/某篇.md',
              changeLabel: '修改',
            ),
            child: const Text('打开'),
          ),
        ),
      ),
    ),
  ));
  await tester.tap(find.text('打开'));
  await tester.pumpAndSettle();
  return api;
}

void main() {
  testWidgets('打开后同时看到改前改后，不用先猜', (tester) async {
    await _open(tester);

    expect(find.text('查看改动'), findsOneWidget);
    // 单栏逐行对比：改前的原文和改后的新文都在，且不再有「现在 / 应用后」两栏。
    expect(find.textContaining('原来的正文'), findsOneWidget);
    expect(find.textContaining('改过的正文'), findsOneWidget);
    expect(find.text('现在'), findsNothing);
    expect(find.text('应用后'), findsNothing);
    expect(find.text('把结尾改得更短'), findsOneWidget);
    // 确认动作排在看之后，文案要说清是「确认」而不是又一次「应用」。
    expect(find.text('确认应用'), findsOneWidget);
    expect(find.text('丢弃'), findsOneWidget);
  });

  testWidgets('改动的行有增删统计，读得出动了多少', (tester) async {
    await _open(tester);
    // 一删一增两行，头部给出 +1 / −1。
    expect(find.text('+1'), findsOneWidget);
    expect(find.text('−1'), findsOneWidget);
  });

  testWidgets('确认应用才真的发 apply', (tester) async {
    final api = await _open(tester);
    expect(api.applied, isNull, reason: '只是打开对比页，不该已经应用');

    await tester.tap(find.text('确认应用'));
    await tester.pumpAndSettle();
    expect(api.applied, 'p1');
    // 应用成功就关掉这一页，回到原来的界面。
    expect(find.text('确认应用'), findsNothing);
  });

  testWidgets('应用之前就能「看这篇」，不必先应用', (tester) async {
    final api = await _open(tester);
    expect(find.text('看这篇'), findsOneWidget);

    await tester.tap(find.text('看这篇'));
    await tester.pumpAndSettle();

    // 没有应用，也没有丢弃：只是退出去看原文。
    expect(api.applied, isNull, reason: '「看这篇」不该改变任何东西');
    expect(find.text('确认应用'), findsNothing, reason: '看这篇会关掉对比页');
  });

  testWidgets('新提案时说明是空文件，不是空白一片', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final api = _Api(base: '');
    final controller = AppController(api: api)
      ..baseUrl = 'http://x'
      ..token = 't';
    tester.view.physicalSize = const Size(400, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(MaterialApp(
      theme: aiTheme(controller),
      home: Builder(
        builder: (context) => Scaffold(
          body: Center(
            child: TextButton(
              onPressed: () => showPendingReview(
                context,
                controller,
                id: 'p1',
                target: 'reflections/新篇.md',
                changeLabel: '新建',
              ),
              child: const Text('打开'),
            ),
          ),
        ),
      ),
    ));
    await tester.tap(find.text('打开'));
    await tester.pumpAndSettle();

    // 新建时旧内容为空：整篇都是新增行，不能只留一片空白让人猜。
    expect(find.textContaining('改过的正文'), findsOneWidget);
    final tokens = AiTokens.of(tester.element(find.byType(AiDiffView)));
    final colors = tester
        .widgetList<SelectableText>(find.byType(SelectableText))
        .map((t) => t.style?.color)
        .toList();
    expect(colors, contains(tokens.diffAddText));
    expect(colors, isNot(contains(tokens.diffDelText)));
  });

  testWidgets('front matter 不参与对比，单独标成「应用后不变」', (tester) async {
    SharedPreferences.setMockInitialValues({});
    const frontMatter = '---\ntitle: 认知偏差\noccurredAt: 2026-12-01T09:00:00.000Z\nupdatedAt: 2026-12-02T09:00:00.000Z\n---';
    final api = _Api(frontMatter: frontMatter);
    final controller = AppController(api: api)
      ..baseUrl = 'http://x'
      ..token = 't';
    tester.view.physicalSize = const Size(400, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(MaterialApp(
      theme: aiTheme(controller),
      home: Builder(
        builder: (context) => Scaffold(
          body: Center(
            child: TextButton(
              onPressed: () => showPendingReview(
                context,
                controller,
                id: 'p1',
                target: 'reflections/认知/认知偏差.md',
                changeLabel: '修改',
              ),
              child: const Text('打开'),
            ),
          ),
        ),
      ),
    ));
    await tester.tap(find.text('打开'));
    await tester.pumpAndSettle();

    // 这几行要显式写出来并标成不变，不能被当成待删除的行。
    expect(find.textContaining('标题与时间戳'), findsOneWidget);
    expect(find.textContaining('应用后不变'), findsOneWidget);
    final tokens = AiTokens.of(tester.element(find.byType(AiDiffView)));
    final colors = tester
        .widgetList<SelectableText>(find.byType(SelectableText))
        .where((t) => t.data?.contains('title:') == true)
        .map((t) => t.style?.color)
        .toList();
    expect(colors, isNot(contains(tokens.diffDelText)), reason: 'front matter 不能是删除色');
  });
}
