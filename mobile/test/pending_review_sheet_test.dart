import 'package:aiclaw_mobile/src/api_client.dart';
import 'package:aiclaw_mobile/src/app_controller.dart';
import 'package:aiclaw_mobile/ui/ai_theme.dart';
import 'package:aiclaw_mobile/ui/pending_review_sheet.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 只回答提案详情与角标。
class _Api extends ApiClient {
  _Api({this.base = '原来的正文'});

  final String base;
  String? applied;

  @override
  Future<Map<String, Object?>> getJson(Uri uri, {String token = ''}) async {
    if (uri.path.endsWith('/api/pending/p1')) {
      return {
        'meta': {'id': 'p1', 'summary': '把结尾改得更短', 'changeType': 'update'},
        'base': base,
        'proposed': '改过的正文',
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
  testWidgets('打开后同时显示改前与改后，不用点之前先猜', (tester) async {
    await _open(tester);

    expect(find.text('查看改动'), findsOneWidget);
    expect(find.text('现在'), findsOneWidget);
    expect(find.text('应用后'), findsOneWidget);
    expect(find.textContaining('原来的正文'), findsOneWidget);
    expect(find.textContaining('改过的正文'), findsOneWidget);
    expect(find.text('把结尾改得更短'), findsOneWidget);
    // 确认动作排在看之后，文案要说清是「确认」而不是又一次「应用」。
    expect(find.text('确认应用'), findsOneWidget);
    expect(find.text('丢弃'), findsOneWidget);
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

  testWidgets('新建提案时「现在」说明是空文件，不是空白一片', (tester) async {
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

    expect(find.textContaining('新建文件'), findsOneWidget);
  });
}
