import 'package:aiclaw_mobile/src/api_client.dart';
import 'package:aiclaw_mobile/src/app_controller.dart';
import 'package:aiclaw_mobile/ui/reflection_page.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 心得详情页要能和其它页面一样「左边侧滑退出」。
///
/// 曾经写成 `PopScope(canPop: false, ...)`：本意是离开前先落盘，代价是
/// Flutter 把 `popGestureEnabled` 和 `canPop` 绑在一起，`canPop` 为假时
/// **整个边缘手势都不识别**。用户看到的就是「几种页面里只有这一页滑不动」，
/// 像被刻意区别对待。这组断言把这个退化钉住。
class _FakeApi extends ApiClient {
  /// 每次保存送出去的正文，用来断言「离开时补存」真的发生了。
  final List<String> savedBodies = [];

  @override
  Future<Map<String, Object?>> getJson(Uri uri, {String token = ''}) async {
    if (uri.path.endsWith('/api/reflections/content')) {
      return {
        'reflection': {
          'path': 'reflections/inbox/某篇.md',
          'title': '某篇',
          'body': '第一段正文，够长到可以读。',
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
  }) async {
    if (body is Map && body['body'] is String) {
      savedBodies.add(body['body'] as String);
    }
    return const {'reflection': <String, Object?>{}};
  }
}

Future<AppController> _pump(WidgetTester tester) async {
  tester.view.physicalSize = const Size(400, 900);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);

  final controller = AppController(api: _FakeApi())..baseUrl = 'http://x';
  await tester.pumpWidget(MaterialApp(
    home: Builder(
      builder: (context) => Scaffold(
        body: Center(
          child: ElevatedButton(
            onPressed: () => Navigator.of(context).push(
              MaterialPageRoute<void>(
                builder: (_) => ReflectionPage(
                  controller: controller,
                  path: 'reflections/inbox/某篇.md',
                ),
              ),
            ),
            child: const Text('打开'),
          ),
        ),
      ),
    ),
  ));
  await tester.tap(find.text('打开'));
  await tester.pumpAndSettle();
  return controller;
}

/// 路由这一层看到的 `canPop`。iOS 的边缘手势就是看它决定要不要识别。
///
/// 用 `byWidgetPredicate` 而不是 `find.byType(PopScope)`：后者比较
/// `runtimeType` 是否完全相等，而页面里写的是 `PopScope<Object?>`，
/// 不带类型参数的 `PopScope` 是 `PopScope<dynamic>`，两者对不上会找不到。
bool? _canPop(WidgetTester tester) {
  final finder = find.byWidgetPredicate((widget) => widget is PopScope);
  for (final element in finder.evaluate()) {
    return (element.widget as PopScope<Object?>).canPop;
  }
  return null;
}

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  testWidgets('进页面就能侧滑返回：canPop 不能是 false', (tester) async {
    await _pump(tester);
    expect(find.byType(ReflectionPage), findsOneWidget);

    expect(_canPop(tester), isTrue,
        reason: 'canPop=false 会把 iOS 边缘手势整个关掉，'
            '表现成「这一页不能侧滑」');
  });

  testWidgets('编辑之后仍然可以侧滑：脏数据不该关掉手势', (tester) async {
    await _pump(tester);

    // 敲一个字，页面进入脏状态。
    final fields = find.byType(TextField);
    final body = fields.at(fields.evaluate().length - 1);
    await tester.enterText(body, '第一段正文，够长到可以读。改一个字');
    await tester.pump();

    expect(_canPop(tester), isTrue,
        reason: '每敲一个字都脏，若按 _dirty 关手势，'
            '等于「只要在打字就还是滑不动」');

    // 真的能离开：模拟系统手势已经完成 pop 后的状态。
    final navigator = tester.state<NavigatorState>(find.byType(Navigator).first);
    expect(navigator.canPop(), isTrue);
  });

  testWidgets('手势直接 pop 之后，还在 debounce 里的内容仍会补存', (tester) async {
    final api = _FakeApi();
    final controller = AppController(api: api)..baseUrl = 'http://x';
    tester.view.physicalSize = const Size(400, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(MaterialApp(
      home: Builder(
        builder: (context) => Scaffold(
          body: Center(
            child: ElevatedButton(
              onPressed: () => Navigator.of(context).push(
                MaterialPageRoute<void>(
                  builder: (_) => ReflectionPage(
                    controller: controller,
                    path: 'reflections/inbox/某篇.md',
                  ),
                ),
              ),
              child: const Text('打开'),
            ),
          ),
        ),
      ),
    ));
    await tester.tap(find.text('打开'));
    await tester.pumpAndSettle();

    // 敲一个字就立刻走：此时自动保存的 1 秒 debounce 还没到。
    final fields = find.byType(TextField);
    final body = fields.at(fields.evaluate().length - 1);
    await tester.enterText(body, '第一段正文，够长到可以读。刚敲的字');
    await tester.pump();

    final navigator = tester.state<NavigatorState>(find.byType(Navigator).first);
    navigator.pop();
    await tester.pumpAndSettle();

    expect(api.savedBodies, isNotEmpty,
        reason: '手势是系统直接 pop 的，_leave 不会执行；'
            '不补一次保存，最后 1 秒的输入就跟着页面一起没了');
    expect(api.savedBodies.last, contains('刚敲的字'));
  });
}
