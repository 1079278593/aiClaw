import 'package:aiclaw_mobile/src/api_client.dart';
import 'package:aiclaw_mobile/src/app_controller.dart';
import 'package:aiclaw_mobile/ui/person_page.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 只回答人物页进入时读到的几处接口。
class _Api extends ApiClient {
  Map<String, Object?>? lastOrganize;
  bool organizing = false;
  List<Map<String, Object?>> sessions = [
    {'id': 's1', 'title': '很长的对话名称用来挤压窄屏布局', 'updatedAt': '2026-01-01T00:00:00.000Z'},
  ];
  int created = 0;

  @override
  Future<Map<String, Object?>> getJson(Uri uri, {String token = ''}) async {
    if (uri.path.endsWith('/api/app-state')) {
      return {'autoOrganizeEffective': true, 'recentModels': <Object?>[]};
    }
    if (uri.path.endsWith('/sessions')) {
      return {'sessions': sessions};
    }
    if (uri.path.endsWith('/entries')) {
      return {'entries': <Object?>[], 'hasMore': false};
    }
    if (uri.path.contains('/api/people/')) {
      return {
        'person': {
          'id': 'p1',
          'name': '阿宁',
          'nicknames': <Object?>[],
          'shortNames': <Object?>[],
          if (lastOrganize != null) 'lastOrganize': lastOrganize,
        },
        'profile': '档案',
        'digest': '摘要',
        'current': '按他怕被否定的性格来回复',
        'organizing': organizing,
      };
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
    if (method == 'POST' && uri.path.endsWith('/sessions')) {
      created += 1;
      final session = {
        'id': 'new$created',
        'title': '新对话',
        'updatedAt': '2026-02-01T00:00:00.000Z',
      };
      sessions = [session, ...sessions];
      return {'session': session};
    }
    return const {};
  }
}

Future<void> _pump(WidgetTester tester, AppController controller, {Size size = const Size(400, 900)}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  await tester.pumpWidget(MaterialApp(
    home: PersonPage(controller: controller, personId: 'p1', initialName: '阿宁'),
  ));
  await tester.pumpAndSettle();
}

/// 打开右侧抽屉。手机版没有页签行，导航与会话列表都在这里。
Future<void> _openDrawer(WidgetTester tester) async {
  await tester.tap(find.byTooltip('原文 / 摘要 / 档案 / 对话'));
  await tester.pumpAndSettle();
}

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  for (final size in const [Size(320, 640), Size(400, 900)]) {
    testWidgets('人物页在 ${size.width.toInt()} 宽不出溢出', (tester) async {
      final controller = AppController(api: _Api())..baseUrl = 'http://x'..token = 't';
      await _pump(tester, controller, size: size);

      final error = tester.takeException();
      expect(error, isNull, reason: '窄屏出现布局溢出：$error');
      // 默认进原文，抽屉里才放页签，正文区不再被页签行占掉。
      expect(find.text('原文'), findsNothing);
    });
  }

  testWidgets('从右边缘往左滑能直接拉出抽屉', (tester) async {
    final controller = AppController(api: _Api())..baseUrl = 'http://x'..token = 't';
    await _pump(tester, controller);

    expect(find.text('新建对话'), findsNothing);
    // 起点离右边缘 45，比 Material 自带的 20 边缘区宽，验证自定义热区真的生效。
    // 方向是从右侧往左划入，和 iOS 返回手势（左边缘往右划）正好相反。
    await tester.flingFrom(
      Offset(tester.view.physicalSize.width - 45, 200),
      const Offset(-300, 0),
      900,
    );
    await tester.pumpAndSettle();

    expect(find.text('新建对话'), findsOneWidget, reason: '从右边缘左滑应唤起抽屉');
    expect(tester.takeException(), isNull);
  });

  testWidgets('从左边缘往右划不会误开抽屉', (tester) async {
    final controller = AppController(api: _Api())..baseUrl = 'http://x'..token = 't';
    await _pump(tester, controller);

    // 这是系统的「返回」手势方向，不能拿来开右侧抽屉。
    await tester.flingFrom(const Offset(20, 200), const Offset(300, 0), 900);
    await tester.pumpAndSettle();

    expect(find.text('新建对话'), findsNothing, reason: '左边缘右划是返回，不该开抽屉');
    expect(tester.takeException(), isNull);
  });

  testWidgets('抽屉第一段是原文/摘要/档案/新建对话，下面是这个人的对话', (tester) async {
    final controller = AppController(api: _Api())..baseUrl = 'http://x'..token = 't';
    await _pump(tester, controller);
    await _openDrawer(tester);

    for (final label in const ['原文', '摘要', '档案', '新建对话']) {
      expect(find.text(label), findsOneWidget, reason: '抽屉缺少 $label');
    }
    // 当前页有勾选标记，后面才是对话列表。
    expect(find.byIcon(Icons.check), findsOneWidget);
    expect(find.text('很长的对话名称用来挤压窄屏布局'), findsOneWidget);
    expect(find.byType(Divider), findsWidgets);
    expect(tester.takeException(), isNull);
  });

  testWidgets('从抽屉切到摘要页显示摘要与当前判断', (tester) async {
    final controller = AppController(api: _Api())..baseUrl = 'http://x'..token = 't';
    await _pump(tester, controller);
    await _openDrawer(tester);

    await tester.tap(find.text('摘要'));
    await tester.pumpAndSettle();

    // 抽屉已关闭（页签行上的勾选标记随之消失），进入摘要页。
    expect(find.byIcon(Icons.check), findsNothing);
    // 当前判断每轮都注入模型，也该看得见。
    expect(find.text('当前判断'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('新建对话会切到对话页，并显示会话名与列表入口', (tester) async {
    final api = _Api();
    final controller = AppController(api: api)..baseUrl = 'http://x'..token = 't';
    await _pump(tester, controller);
    await _openDrawer(tester);

    await tester.tap(find.text('新建对话'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));

    expect(api.created, 1);
    expect(find.text('列表'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('点抽屉里的会话进入对话页', (tester) async {
    final controller = AppController(api: _Api())..baseUrl = 'http://x'..token = 't';
    await _pump(tester, controller);
    await _openDrawer(tester);

    await tester.tap(find.text('很长的对话名称用来挤压窄屏布局'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));

    expect(find.text('列表'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('抽屉底部有自动整理开关和整理结局', (tester) async {
    final api = _Api()
      ..lastOrganize = {
        'at': '2026-05-01T02:03:00.000Z',
        'status': 'failed',
        'message': '整理用的模型没有配置',
      };
    final controller = AppController(api: api)..baseUrl = 'http://x'..token = 't';
    await _pump(tester, controller, size: const Size(320, 640));
    await _openDrawer(tester);

    expect(find.text('自动整理'), findsOneWidget);
    expect(find.textContaining('上次整理失败'), findsOneWidget);
    expect(find.textContaining('整理用的模型没有配置'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('原文页的说话人是三选一分段，不是开关加一个会变字的按钮', (tester) async {
    final controller = AppController(api: _Api())..baseUrl = 'http://x'..token = 't';
    await _pump(tester, controller);

    // 三档同时可见，才能看出当前在哪一档。
    expect(find.text('自己'), findsOneWidget);
    expect(find.text('对方'), findsOneWidget);
    expect(find.text('自述'), findsOneWidget);
    // 旧实现里的 Switch 与「自述中」这个只改文案的按钮都不该再出现。
    expect(find.byType(Switch), findsNothing);
    expect(find.text('自述中'), findsNothing);
    // 默认是原话，提示语说明这一条会存成原话。
    expect(find.text('记一句原话'), findsOneWidget);

    // 切到自述后仍能一眼看出选中档，提示语换成「我写的经过」。
    await tester.tap(find.text('自述'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(find.text('自述中'), findsNothing);
    expect(find.text('写下经过、想法或情境'), findsOneWidget);
    expect(find.text('记一句原话'), findsNothing);
  });

  testWidgets('键盘开着时点原文空白先收键盘，不弹修改框', (tester) async {
    final controller = AppController(api: _Api())..baseUrl = 'http://x'..token = 't';
    await _pump(tester, controller);

    // 输入框拿到焦点，相当于键盘弹起。
    await tester.tap(find.byType(TextField).first);
    await tester.pumpAndSettle();
    expect(FocusManager.instance.primaryFocus, isNotNull);

    // 点空白区：只该收键盘。
    await tester.tap(find.byType(ListView).first);
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(find.byType(AlertDialog), findsNothing);
  });
}
