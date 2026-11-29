import 'dart:convert';

import 'package:aiclaw_mobile/src/api_client.dart';
import 'package:aiclaw_mobile/src/app_controller.dart';
import 'package:aiclaw_mobile/src/live_socket.dart';
import 'package:aiclaw_mobile/src/saved_account.dart';
import 'package:aiclaw_mobile/ui/ai_theme.dart';
import 'package:aiclaw_mobile/ui/connect_page.dart';
import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 不会真的连 WebSocket：测试里只关心连接页与账号切换。
class _NoSocket extends LiveSocket {
  _NoSocket()
      : super(
          onMessage: (_) {},
          onAuthRejected: () {},
          onStatus: (_) {},
        );

  @override
  Future<void> connect(Uri uri, {String token = ''}) async {}

  @override
  Future<void> stop() async {}
}

/// 三台「服务器」，各自认一个 token。地址决定 config 里的 accountId。
class _Api extends ApiClient {
  _Api({Set<String> failFor = const {}}) : failFor = {...failFor};

  /// 这些 baseUrl 一律 401，用来模拟令牌失效。可以先登录再往里加。
  final Set<String> failFor;
  int configCalls = 0;

  @override
  Future<Map<String, Object?>> getJson(Uri uri, {String token = ''}) async {
    final base = '${uri.scheme}://${uri.authority}';
    if (uri.path.endsWith('/health')) {
      return {'authRequired': true};
    }
    if (uri.path.endsWith('/api/config')) {
      configCalls += 1;
      if (failFor.contains(base) || token.isEmpty) {
        throw ApiException(401, '凭证无效');
      }
      return {
        'availableProviders': ['zai'],
        'defaultProvider': 'zai',
        'defaultModel': 'glm-4.7',
        'defaultThinkingEffort': 'off',
        'triliumEnabled': false,
        'authRequired': true,
        'accountId': base.contains('3001') ? '租户A' : 'default',
      };
    }
    return const {};
  }
}

Future<AppController> _controller(_Api api) async {
  SharedPreferences.setMockInitialValues({});
  FlutterSecureStorage.setMockInitialValues({});
  final controller = AppController(api: api, liveSocket: _NoSocket());
  await controller.loadSaved();
  return controller;
}

Future<void> _pumpConnect(WidgetTester tester, AppController controller) async {
  tester.view.physicalSize = const Size(400, 900);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  await tester.pumpWidget(MaterialApp(
    theme: aiTheme(controller),
    home: ConnectPage(controller: controller),
  ));
  await tester.pump();
}

void main() {
  testWidgets('没有账号时直接显示表单', (tester) async {
    final controller = await _controller(_Api());
    await _pumpConnect(tester, controller);

    expect(find.text('连接 aiClaw'), findsOneWidget);
    expect(find.widgetWithText(FilledButton, '连接'), findsOneWidget);
    expect(find.text('添加账号'), findsNothing);
  });

  testWidgets('连接成功后账号被记住，连接页下一次显示成卡片', (tester) async {
    final controller = await _controller(_Api());
    final error = await controller.signIn('http://192.168.1.10:3000', 't1');
    expect(error, isNull);
    expect(controller.accounts, hasLength(1));
    expect(controller.accounts.first.accountId, 'default');

    controller.ready = false;
    await _pumpConnect(tester, controller);

    expect(find.text('账号'), findsOneWidget);
    expect(find.text('default'), findsOneWidget);
    expect(find.text('http://192.168.1.10:3000'), findsOneWidget);
    expect(find.text('上次使用'), findsOneWidget);
    expect(find.text('添加账号'), findsOneWidget);
  });

  testWidgets('点卡片就切账号，不用再输令牌', (tester) async {
    final api = _Api();
    final controller = await _controller(api);
    await controller.signIn('http://192.168.1.10:3000', 't1');
    await controller.signIn('http://192.168.1.10:3001', 't2');
    expect(controller.accounts.map((a) => a.accountId), ['租户A', 'default']);

    controller.ready = false;
    await _pumpConnect(tester, controller);
    final callsBefore = api.configCalls;

    await tester.tap(find.text('default'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));

    expect(controller.ready, isTrue);
    expect(controller.baseUrl, 'http://192.168.1.10:3000');
    expect(api.configCalls, greaterThan(callsBefore), reason: '应重新验证并读取 config');
    // 切过去以后重新排序：刚用的排最前。
    expect(controller.accounts.first.accountId, 'default');
  });

  testWidgets('令牌失效时报错并展开表单，条目本身不删', (tester) async {
    final api = _Api();
    final controller = await _controller(api);
    // 先让登录成功，再让这台机器开始 401：模拟令牌在服务端被轮换掉。
    await controller.signIn('http://192.168.1.10:3000', 'good');
    api.failFor.add('http://192.168.1.10:3000');
    controller.ready = false;

    await _pumpConnect(tester, controller);
    await tester.tap(find.text('default'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));

    expect(controller.accounts, hasLength(1), reason: '401 不该把账号记录删掉');
    expect(find.text('凭证无效'), findsOneWidget);
    expect(find.widgetWithText(FilledButton, '连接'), findsOneWidget, reason: '应展开表单让人补令牌');
  });

  testWidgets('菜单可以移除记录，移除后回到表单；只影响本机', (tester) async {
    final controller = await _controller(_Api());
    await controller.signIn('http://192.168.1.10:3000', 't1');
    controller.ready = false;
    await _pumpConnect(tester, controller);

    await tester.tap(find.byTooltip('账号操作'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('移除记录'));
    await tester.pumpAndSettle();
    expect(find.textContaining('只删掉这台设备上保存的'), findsOneWidget);

    await tester.tap(find.widgetWithText(TextButton, '移除'));
    await tester.pumpAndSettle();

    expect(controller.accounts, isEmpty);
    expect(find.widgetWithText(FilledButton, '连接'), findsOneWidget);
  });

  testWidgets('窄屏 320 宽时账号卡片不溢出', (tester) async {
    final controller = await _controller(_Api());
    await controller.signIn('http://192.168.1.10:3000', 't1');
    await controller.signIn('http://192.168.1.10:3001', 't2');
    controller.ready = false;

    tester.view.physicalSize = const Size(320, 640);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(MaterialApp(home: ConnectPage(controller: controller)));
    await tester.pump();

    expect(tester.takeException(), isNull);
  });

  test('账号 id 稳定：地址或账号 id 变了才是新条目', () {
    const a = SavedAccount(baseUrl: 'http://x:3000', token: 't1', accountId: 'default');
    final sameAccount = a.copyWith(token: 'rotated');
    final otherBase = a.copyWith(baseUrl: 'http://y:3000');
    final otherAccount = a.copyWith(accountId: 'tenant');

    expect(sameAccount.id, a.id, reason: 'token 轮换不该分裂成两条');
    expect(otherBase.id, isNot(a.id));
    expect(otherAccount.id, isNot(a.id));
  });

  test('账号列表整条存在安全存储里，不落 SharedPreferences', () async {
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({});
    final controller = AppController(api: _Api(), liveSocket: _NoSocket());
    await controller.loadSaved();
    await controller.signIn('http://192.168.1.10:3000', 'secret-token');

    final stored = await controller.storage.read(key: 'saved-accounts');
    expect(stored, isNotNull);
    expect(stored, contains('secret-token'));

    final fresh = AppController(api: _Api(), liveSocket: _NoSocket());
    await fresh.loadSaved();
    expect(fresh.accounts, hasLength(1));
    expect(fresh.accounts.first.token, 'secret-token');
    expect(jsonDecode(stored!), isA<List<Object?>>());
  });

  test('autoConnect 用最近一条账号自动连，失败不回崩溃', () async {
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({});
    final api = _Api(failFor: {'http://192.168.1.10:3000'});
    final controller = AppController(api: api, liveSocket: _NoSocket());
    await controller.loadSaved();
    await controller.signIn('http://192.168.1.10:3001', 't2');
    controller.ready = false;

    await controller.autoConnect();
    expect(controller.ready, isTrue);
    expect(controller.baseUrl, 'http://192.168.1.10:3001');
  });
}
