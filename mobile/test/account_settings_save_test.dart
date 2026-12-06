import 'package:aiclaw_mobile/src/api_client.dart';
import 'package:aiclaw_mobile/src/app_controller.dart';
import 'package:aiclaw_mobile/ui/account_settings_page.dart';
import 'package:aiclaw_mobile/ui/ai_theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 「服务与模型」页保存后，状态文案要立刻变。
///
/// 曾经的 bug：`_save()` 把 PUT 的返回丢掉了，密钥输入框虽然被清空，但
/// 「已填写 / 未填写」用的还是进页面时那份 `configured`。于是第一次填写并
/// 保存后，标题仍然是「未填写」，必须退出重进才变成「已填写」——
/// 用户会以为根本没保存上。
///
/// 服务端 PUT 的返回和 GET 是同一个形状，所以修法是拿返回值直接刷新状态，
/// 不必再多打一次接口。
class _Api extends ApiClient {
  /// 服务端当前的「有没有存密钥」状态。PUT 之后翻成 true
  /// （对应真服务端写盘后返回的视图）。
  bool configured = false;
  int puts = 0;

  Map<String, Object?> _view() => {
    'accountId': 'me',
    'defaultProvider': 'commandcode',
    'defaultModel': 'z-ai/glm-5.3-flash',
    'providers': [
      {
        'id': 'commandcode',
        'label': 'Command Code',
        'configured': configured,
        'models': [
          {'id': 'z-ai/glm-5.3-flash', 'label': 'glm-5.3-flash'},
        ],
      },
    ],
    'trilium': {'configured': false, 'baseUrl': ''},
    'tavily': {'configured': false},
  };

  @override
  Future<Map<String, Object?>> getJson(Uri uri, {String token = ''}) async => _view();

  @override
  Future<Map<String, Object?>> sendJson(
    String method,
    Uri uri, {
    String token = '',
    Map<String, Object?>? body,
  }) async {
    puts += 1;
    // 真服务端在写盘之后会认为「已配置」，返回的视图里 configured 就是 true。
    configured = true;
    return _view();
  }
}

AppController _controller(ApiClient api) => AppController(api: api)
  ..baseUrl = 'http://example.invalid:3000'
  ..token = 't';

Future<void> _pump(WidgetTester tester, AppController controller) async {
  tester.view.physicalSize = const Size(420, 900);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  await tester.pumpWidget(MaterialApp(
    theme: aiTheme(controller),
    home: AccountSettingsPage(controller: controller),
  ));
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 400));
}

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  testWidgets('填完 key 保存后当场变「已填写」，不用退出重进', (tester) async {
    final api = _Api();
    final controller = _controller(api);
    await _pump(tester, controller);

    // 进来是未填写。
    expect(find.text('Command Code（未填写）'), findsOneWidget);

    // 填 key 并保存。用标签定位，因为页面上现在有多个 TextField。
    final field = find.widgetWithText(TextField, 'Command Code（未填写）');
    await tester.enterText(field, 'sk-test-key');
    await tester.pump();
    await tester.tap(find.widgetWithText(FilledButton, '保存'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));

    expect(api.puts, 1, reason: '应该真的发了一次保存');
    // 关键断言：不退出这个页面，文案也已经变了。
    expect(find.text('Command Code（已填写）'), findsOneWidget,
        reason: '保存后要立刻反映服务端状态，不能等重新进页面');
    expect(find.text('Command Code（未填写）'), findsNothing);
    // 清空后这个密钥框的文字又变回「未填写」，所以要用结构定位而不是文字。
    // 页面上第一个密码框就是 Command Code（模型密钥按 provider 顺序排）。
    final secretField = find.byWidgetPredicate(
      (widget) => widget is TextField && widget.obscureText == true,
    ).first;
    expect(tester.widget<TextField>(secretField).controller?.text ?? '', isEmpty);
    expect(tester.takeException(), isNull);
  });

  testWidgets('保存后不再算「有未保存改动」', (tester) async {
    final api = _Api();
    await _pump(tester, _controller(api));

    await tester.enterText(find.widgetWithText(TextField, 'Command Code（未填写）'), 'sk-test-key');
    await tester.pump();
    expect(find.text('有未保存的改动'), findsOneWidget);

    await tester.tap(find.widgetWithText(FilledButton, '保存'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));

    expect(find.text('有未保存的改动'), findsNothing);
    expect(find.text('已保存'), findsOneWidget);
  });
}
