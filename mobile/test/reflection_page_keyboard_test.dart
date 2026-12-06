import 'package:aiclaw_mobile/src/api_client.dart';
import 'package:aiclaw_mobile/src/app_controller.dart';
import 'package:aiclaw_mobile/ui/reflection_page.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 一篇文章读回来就够：本组只验证键盘与焦点，不验证保存。
class _FakeApi extends ApiClient {
  @override
  Future<Map<String, Object?>> getJson(Uri uri, {String token = ''}) async {
    if (uri.path.endsWith('/api/reflections/content')) {
      return {
        'reflection': {
          'path': 'reflections/inbox/某篇.md',
          'title': '某篇',
          'body': '第一段正文，够长到可以读。\n\n第二段正文。',
        },
      };
    }
    return const {};
  }

  @override
  Future<Map<String, Object?>> sendJson(
    String method,
    Uri uri, {
    String token = '',
    Object? body,
  }) async =>
      const {'reflection': <String, Object?>{}};
}

Future<AppController> _pump(WidgetTester tester) async {
  tester.view.physicalSize = const Size(400, 900);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);

  final controller = AppController(api: _FakeApi())..baseUrl = 'http://x';
  await tester.pumpWidget(MaterialApp(
    home: ReflectionPage(controller: controller, path: 'reflections/inbox/某篇.md'),
  ));
  await tester.pumpAndSettle();
  return controller;
}

/// 正文里有没有焦点。焦点在 = 键盘会弹起来。
bool _editing(WidgetTester tester) {
  for (final element in find.byType(TextField).evaluate()) {
    final node = (element.widget as TextField).focusNode;
    if (node?.hasFocus == true) return true;
  }
  return false;
}

/// 点正文，让键盘起来。测试环境没有真键盘，直接要焦点。
Future<void> _focusBody(WidgetTester tester) async {
  final fields = find.byType(TextField);
  final body = fields.at(fields.evaluate().length - 1);
  tester.widget<TextField>(body).focusNode?.requestFocus();
  await tester.pump();
}

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  testWidgets('点正文之外的地方能收起键盘，不用离开这一页', (tester) async {
    await _pump(tester);
    await _focusBody(tester);
    expect(_editing(tester), isTrue, reason: '前置条件：正在编辑');

    // 正文底部的留白区：用户读完最后一段想收键盘，最常见的落点。
    await tester.tapAt(const Offset(200, 780));
    await tester.pump();
    expect(_editing(tester), isFalse, reason: '点留白应收起键盘');
    // 还在这一页：文章没有被 pop 掉。
    expect(find.byType(ReflectionPage), findsOneWidget);
  });

  testWidgets('编辑时顶栏换成「完成」，点了就收键盘', (tester) async {
    await _pump(tester);
    expect(find.text('完成'), findsNothing, reason: '没在编辑时不占一个按钮位');

    await _focusBody(tester);
    // 焦点变化先落到 FocusNode，`_onFocusChanged` 里的 setState 要等下一帧。
    await tester.pump();
    expect(find.text('完成'), findsOneWidget);

    await tester.tap(find.text('完成'));
    await tester.pump();
    expect(_editing(tester), isFalse);
    expect(find.text('完成'), findsNothing, reason: '收键盘后恢复原来的图标');
  });

  testWidgets('滚正文也会收键盘（滚动就是在读）', (tester) async {
    await _pump(tester);
    await _focusBody(tester);
    expect(_editing(tester), isTrue);

    await tester.drag(find.byType(ListView).first, const Offset(0, -160));
    await tester.pump();
    expect(_editing(tester), isFalse, reason: '滑动阅读时键盘应当让位');
  });

  testWidgets('键盘弹起时框架自己把光标滚进可视区，不能因此收键盘', (tester) async {
    await _pump(tester);
    await _focusBody(tester);
    expect(_editing(tester), isTrue);

    // 键盘弹起 = 视口变矮。框架会调 `ensureVisible` 把光标那一行滚进来，
    // 这也是一次 `ScrollUpdateNotification`，但 `dragDetails` 是 null。
    //
    // 曾经这里不区分来源，于是：点正文 → 键盘弹起 → 框架滚动 → 收键盘
    // → 键盘落下。表现正是「刚要弹起来又退回去」。
    final scrollable = tester.state<ScrollableState>(find.byType(Scrollable).first);
    scrollable.position.jumpTo(scrollable.position.pixels + 120);
    await tester.pump();

    expect(_editing(tester), isTrue,
        reason: '框架为让出键盘做的滚动不是「用户在读」，不该收键盘');
  });
}
