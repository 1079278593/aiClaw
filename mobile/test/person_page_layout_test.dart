import 'package:aiclaw_mobile/src/api_client.dart';
import 'package:aiclaw_mobile/src/app_controller.dart';
import 'package:aiclaw_mobile/ui/person_page.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 只回答人物页进入时读到的几处接口。
class _Api extends ApiClient {
  /// 每次拉详情时递增，用来模拟「第一次还在整理、第二次跑完了」。
  int detailCalls = 0;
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
      detailCalls += 1;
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

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  // 页签行是水平的四块，窄屏最容易挤爆；弹层里的列表也要能塞下长标题。
  for (final size in const [Size(320, 640), Size(400, 900)]) {
    testWidgets('人物页在 ${size.width.toInt()} 宽不出溢出', (tester) async {
      final controller = AppController(api: _Api())..baseUrl = 'http://x'..token = 't';
      await _pump(tester, controller, size: size);

      final error = tester.takeException();
      expect(error, isNull, reason: '窄屏出现布局溢出：$error');
      // 四块页签常驻，进了别的页也能回原文。
      for (final label in const ['原文', '摘要', '档案', '对话']) {
        expect(find.text(label), findsWidgets, reason: '缺少页签 $label');
      }
    });
  }

  testWidgets('摘要页签显示摘要正文和未整理的提示', (tester) async {
    final controller = AppController(api: _Api())..baseUrl = 'http://x'..token = 't';
    await _pump(tester, controller);

    await tester.tap(find.widgetWithText(ChoiceChip, '摘要'));
    await tester.pumpAndSettle();

    expect(find.textContaining('还没有摘要'), findsNothing);
    // 当前判断也在这里可见，否则「模型现在按什么判断」无从核对。
    expect(find.text('当前判断'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('对话页签显示会话名与列表入口，不叠第二个 AppBar', (tester) async {
    final controller = AppController(api: _Api())..baseUrl = 'http://x'..token = 't';
    await _pump(tester, controller);

    await tester.tap(find.widgetWithText(ChoiceChip, '对话'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    expect(find.text('很长的对话名称用来挤压窄屏布局'), findsOneWidget);
    expect(find.text('列表'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('滑出列表里有新建对话、会话项和自动整理开关', (tester) async {
    final api = _Api();
    final controller = AppController(api: api)..baseUrl = 'http://x'..token = 't';
    await _pump(tester, controller);

    await tester.tap(find.widgetWithText(ChoiceChip, '对话'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    await tester.tap(find.text('列表'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));

    expect(find.text('新建对话'), findsOneWidget);
    expect(find.text('自动整理'), findsOneWidget);
    expect(find.text('还没整理过'), findsOneWidget);

    // 新建后列表里多一条「新对话」，并且切换过去。
    await tester.tap(find.text('新建对话'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(api.created, 1);
    expect(find.text('新对话'), findsWidgets);
  });

  testWidgets('整理失败时列表里的状态说清原因', (tester) async {
    final api = _Api()
      ..lastOrganize = {
        'at': '2026-05-01T02:03:00.000Z',
        'status': 'failed',
        'message': '整理用的模型没有配置',
      };
    final controller = AppController(api: api)..baseUrl = 'http://x'..token = 't';
    await _pump(tester, controller, size: const Size(320, 640));

    await tester.tap(find.widgetWithText(ChoiceChip, '对话'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    await tester.tap(find.text('列表'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));

    expect(tester.takeException(), isNull);
    expect(find.textContaining('上次整理失败'), findsOneWidget);
    expect(find.textContaining('整理用的模型没有配置'), findsOneWidget);
  });

  testWidgets('后台整理在跑时显示「整理中…」', (tester) async {
    final api = _Api()..organizing = true;
    final controller = AppController(api: api)..baseUrl = 'http://x'..token = 't';
    await _pump(tester, controller);

    await tester.tap(find.widgetWithText(ChoiceChip, '对话'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    await tester.tap(find.text('列表'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));

    expect(find.text('整理中…'), findsOneWidget);
  });
}
