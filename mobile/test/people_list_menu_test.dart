import 'package:aiclaw_mobile/src/api_client.dart';
import 'package:aiclaw_mobile/src/app_controller.dart';
import 'package:aiclaw_mobile/ui/ai_theme.dart';
import 'package:aiclaw_mobile/ui/people_list_page.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 记录人物接口的写请求，并让列表能读到两个人。
class _Api extends ApiClient {
  _Api({this.people = const []});

  List<Map<String, Object?>> people;
  final calls = <String>[];

  @override
  Future<Map<String, Object?>> getJson(Uri uri, {String token = ''}) async {
    if (uri.path.endsWith('/api/people')) return {'people': people};
    return const {};
  }

  @override
  Future<Map<String, Object?>> sendJson(
    String method,
    Uri uri, {
    String token = '',
    Map<String, Object?>? body,
  }) async {
    calls.add('$method ${uri.path} ${body ?? ''}');
    if (method == 'PATCH') {
      // 改名后重新拉列表时，服务端返回的就是新名字。
      people = [
        for (final person in people)
          if (person['id'] == uri.pathSegments.last)
            {...person, 'name': body?['name']}
          else
            person,
      ];
    }
    if (method == 'DELETE') {
      people = [
        for (final person in people)
          if (person['id'] != uri.pathSegments.last) person,
      ];
    }
    return const {'ok': true};
  }
}

const _people = [
  {
    'id': 'p1',
    'name': '阿宁',
    'preview': '他说过不想再被否定了',
    'updatedAt': '2026-01-02T00:00:00.000Z',
    'nicknames': <Object?>[],
  },
];

Future<void> _pump(WidgetTester tester, AppController controller) async {
  tester.view.physicalSize = const Size(400, 900);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  await tester.pumpWidget(MaterialApp(
    theme: aiTheme(controller),
    home: PeopleListPage(controller: controller),
  ));
  await tester.pumpAndSettle();
}

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  testWidgets('长按人物卡片弹出重命名与删除', (tester) async {
    final api = _Api(people: [..._people]);
    final controller = AppController(api: api)
      ..baseUrl = 'http://x'
      ..token = 't';
    await _pump(tester, controller);

    await tester.longPress(find.text('阿宁'));
    await tester.pumpAndSettle();

    expect(find.text('重命名'), findsOneWidget);
    expect(find.text('删除'), findsOneWidget);
    // 标题里带上是谁，避免删错人。
    expect(find.text('阿宁'), findsNWidgets(2));
  });

  testWidgets('重命名把新称呼 PATCH 到这条人物', (tester) async {
    final api = _Api(people: [..._people]);
    final controller = AppController(api: api)
      ..baseUrl = 'http://x'
      ..token = 't';
    await _pump(tester, controller);

    await tester.longPress(find.text('阿宁'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('重命名'));
    await tester.pumpAndSettle();

    // 对话框里预填当前称呼，改完点保存。
    final field = tester.widget<TextField>(find.byType(TextField));
    expect(field.controller?.text, '阿宁');
    await tester.enterText(find.byType(TextField), '阿宁姐');
    await tester.tap(find.widgetWithText(TextButton, '保存'));
    await tester.pumpAndSettle();

    expect(api.calls, hasLength(1));
    expect(api.calls.single, startsWith('PATCH /api/people/p1'));
    expect(api.calls.single, contains('阿宁姐'));
    expect(find.text('阿宁姐'), findsOneWidget);
  });

  testWidgets('没改名字就不发请求', (tester) async {
    final api = _Api(people: [..._people]);
    final controller = AppController(api: api)
      ..baseUrl = 'http://x'
      ..token = 't';
    await _pump(tester, controller);

    await tester.longPress(find.text('阿宁'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('重命名'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(TextButton, '保存'));
    await tester.pumpAndSettle();

    // 空提交会顺手改写 profile.md 里的称呼行，不该发生。
    expect(api.calls, isEmpty);
  });

  testWidgets('删除要先确认，确认后才 DELETE', (tester) async {
    final api = _Api(people: [..._people]);
    final controller = AppController(api: api)
      ..baseUrl = 'http://x'
      ..token = 't';
    await _pump(tester, controller);

    await tester.longPress(find.text('阿宁'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('删除'));
    await tester.pumpAndSettle();

    // 后果要写清楚，不能只问「确定吗」。
    expect(find.text('删除「阿宁」？'), findsOneWidget);
    expect(find.textContaining('不能恢复'), findsOneWidget);

    await tester.tap(find.widgetWithText(TextButton, '取消'));
    await tester.pumpAndSettle();
    expect(api.calls, isEmpty, reason: '取消不该真的删');

    await tester.longPress(find.text('阿宁'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('删除'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(TextButton, '删除'));
    await tester.pumpAndSettle();

    expect(api.calls.single, startsWith('DELETE /api/people/p1'));
    expect(find.text('还没有人'), findsOneWidget);
  });
}
