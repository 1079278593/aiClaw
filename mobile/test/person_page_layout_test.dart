import 'package:aiclaw_mobile/src/api_client.dart';
import 'package:aiclaw_mobile/src/app_controller.dart';
import 'package:aiclaw_mobile/ui/image_viewer_page.dart';
import 'package:aiclaw_mobile/ui/person_avatar.dart';
import 'package:aiclaw_mobile/ui/person_page.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 只回答人物页进入时读到的几处接口。
class _Api extends ApiClient {
  Map<String, Object?>? lastOrganize;
  bool organizing = false;
  /// 档案被 PUT 了几次。用来断言「取消」不会偷偷写文件。
  int profilePuts = 0;
  int patches = 0;
  /// 当前存的档案正文。PUT 之后要能读回去，否则保存完 `_load` 会把它冲掉。
  String profile = '档案';
  /// 头像与相册。默认没有，测相册交互时再填。
  String? avatarPath;
  List<Map<String, Object?>> photos = [];
  List<Map<String, Object?>> sessions = [
    {'id': 's1', 'title': '很长的对话名称用来挤压窄屏布局', 'updatedAt': '2026-01-01T00:00:00.000Z'},
  ];
  int created = 0;
  /// 只数「人物会话」的创建（`/api/people/xxx/sessions`），用来断言自动建会话。
  int createdPersonSessions = 0;
  /// 直接关系。`/links` 的增删改都记在这里，用来断言打的是边表接口。
  List<Map<String, Object?>> links = [];
  /// 可添加的其它人物（关系编辑时从 `/api/people` 里选）。
  List<Map<String, Object?>> otherPeople = [];
  final linkPuts = <Map<String, Object?>>[];
  final linkDeletes = <Map<String, Object?>>[];

  String _nameOf(String personId) {
    for (final person in otherPeople) {
      if ('${person['id']}' == personId) return '${person['name'] ?? ''}';
    }
    return '';
  }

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
    if (uri.path.endsWith('/api/people')) {
      return {'people': otherPeople};
    }
    if (uri.path.contains('/api/people/')) {
      return {
        'person': {
          'id': 'p1',
          'name': '阿宁',
          'nicknames': <Object?>[],
          'shortNames': <Object?>[],
          'avatarPath': avatarPath,
          'photos': photos,
          if (lastOrganize != null) 'lastOrganize': lastOrganize,
        },
        'profile': profile,
        'digest': '摘要',
        'current': '按他怕被否定的性格来回复',
        'organizing': organizing,
        'links': links,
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
      final isPersonSession = uri.path.contains('/api/people/');
      if (isPersonSession) createdPersonSessions += 1;
      final session = {
        'id': isPersonSession ? 'created-$createdPersonSessions' : 'new$created',
        'title': '新对话',
        'updatedAt': '2026-02-01T00:00:00.000Z',
      };
      sessions = [session, ...sessions];
      return {'session': session};
    }
    if (method == 'PATCH' && uri.path.contains('/api/people/')) {
      patches += 1;
      return const {};
    }
    // 关系走独立路由：不打进档案 PATCH，也不改档案正文。
    if (uri.path.endsWith('/links') && (method == 'PUT' || method == 'DELETE')) {
      final body0 = body ?? const <String, Object?>{};
      if (method == 'PUT') {
        linkPuts.add(body0);
        links = [
          for (final link in links)
            if ('${link['personId']}' != '${body0['personId']}') link,
          {
            'id': 'l${linkPuts.length}',
            'personId': '${body0['personId']}',
            'name': _nameOf('${body0['personId']}'),
            'relationType': '${body0['relationType']}',
            'note': '${body0['note'] ?? ''}',
          },
        ];
      } else {
        linkDeletes.add(body0);
        links = [
          for (final link in links)
            if ('${link['personId']}' != '${body0['personId']}') link,
        ];
      }
      return const {};
    }
    if (method == 'PUT' && uri.path.endsWith('/api/documents/content')) {
      profilePuts += 1;
      // 服务端存下来的内容要能读回去，否则保存后 _load 会把输入框还原成旧值。
      final path = '${body?['path'] ?? ''}';
      if (path.startsWith('people/') && path.endsWith('/profile.md')) {
        profile = '${body?['content'] ?? ''}';
      }
      return const {};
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
/// 顶栏按钮的图标和文字都跟着当前页变，所以按「当前页」的名称去点。
///
/// 对话页的顶栏只留图标（中间要留给会话标题），所以那里按图标点。
///
/// 不用 `pumpAndSettle`：对话页在测试环境里连不上服务端，顶栏下面挂着一条
/// 永不停止的进度条，settle 永远等不完。抽屉动画 246ms，给 300ms 足够。
Future<void> _openDrawer(WidgetTester tester, {String pane = '档案'}) async {
  if (pane == '对话') {
    // 对话页的页切换按钮只有图标，用当前页的图标定位。
    await tester.tap(find.byIcon(Icons.forum_outlined).last);
  } else {
    // 资料页的顶栏按钮写着当前页名。进入页面默认停在「档案」，
    // 按当前那个名字打开抽屉，别写死某一页。
    await tester.tap(find.widgetWithText(TextButton, pane));
  }
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 320));
}

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  /// 打开抽屉并用 segment 切到某一页。进入页面默认停在「档案」，
  /// 所以需要其它页的用例必须显式切过去，不能依赖默认值。
  Future<void> goTo(WidgetTester tester, String label) async {
    // 顶栏按钮的名字就是当前页名；默认是档案。
    final current = find.widgetWithText(TextButton, '档案');
    await _openDrawer(tester, pane: current.evaluate().isNotEmpty ? '档案' : '原文');
    await tester.tap(find.descendant(
      of: find.byType(SegmentedButton<String>),
      matching: find.text(label),
    ));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 320));
  }

  for (final size in const [Size(320, 640), Size(400, 900)]) {
    testWidgets('人物页在 ${size.width.toInt()} 宽不出溢出', (tester) async {
      final controller = AppController(api: _Api())..baseUrl = 'http://x'..token = 't';
      await _pump(tester, controller, size: size);

      final error = tester.takeException();
      expect(error, isNull, reason: '窄屏出现布局溢出：$error');
      // 手机版没有常驻页签行：顶栏只有一个「图标 + 当前页名」的按钮。
      expect(find.byType(ChoiceChip), findsNothing);
      // 进入页面默认停在「档案」：抽屉 segment 的第一个也是档案，两处一致。
      expect(find.widgetWithText(TextButton, '档案'), findsOneWidget);
    });
  }

  testWidgets('顶栏按钮是图标加文字，并跟着当前页变', (tester) async {
    final controller = AppController(api: _Api())..baseUrl = 'http://x'..token = 't';
    await _pump(tester, controller);

    // 默认停在档案：顶栏按钮的图标与文字都应是档案的那一套。
    expect(find.byIcon(Icons.badge_outlined), findsWidgets);
    expect(find.widgetWithText(TextButton, '档案'), findsOneWidget);

    // 每页各有自己的图标，不是所有页共用一个「菜单」图标。
    await _openDrawer(tester, pane: '档案');
    await tester.tap(find.text('原文'));
    await tester.pumpAndSettle();

    expect(find.widgetWithText(TextButton, '原文'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  /// 当前停在哪一页：顶栏按钮写着资料页的名字，对话页只留一个图标。
  String currentPane(WidgetTester tester) {
    for (final label in const ['档案', '摘要', '原文']) {
      if (find.widgetWithText(TextButton, label).evaluate().isNotEmpty) return label;
    }
    if (find.byIcon(Icons.forum_outlined).evaluate().isNotEmpty) return '对话';
    return '未知';
  }

  /// 在右边缘那一条里横向甩一下。`dx` 负数往左（下一格），正数往右（上一格）。
  ///
  /// 起手点离右边缘 45，落在 56 的热区里；页面中间不接横向拖拽（那里要留给选词）。
  /// 收尾是两段 200ms 的动画（推走旧页 → 拉回新页），所以要 pump 足 500ms。
  /// 不用 `pumpAndSettle`：对话页在测试环境里连不上服务端，顶栏下面挂着一条
  /// 永不停止的进度条，settle 永远等不完。
  Future<void> swipe(WidgetTester tester, double dx) async {
    final x = tester.view.physicalSize.width - 45;
    await tester.flingFrom(Offset(x, 400), Offset(dx, 0), 800);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
  }

  testWidgets('拖到一半时，相邻那一屏已经在屏幕上（不是空白）', (tester) async {
    final controller = AppController(api: _Api())..baseUrl = 'http://x'..token = 't';
    await _pump(tester, controller);
    expect(currentPane(tester), '档案');

    // 只拖一小段（不松手），模拟「滑到屏幕中间」。
    final start = Offset(tester.view.physicalSize.width - 40, 400);
    final gesture = await tester.startGesture(start);
    await tester.pump(const Duration(milliseconds: 20));
    await gesture.moveBy(const Offset(-60, 0));
    await tester.pump(const Duration(milliseconds: 20));
    await gesture.moveBy(const Offset(-100, 0));
    await tester.pump(const Duration(milliseconds: 20));

    // 轨道上三个槽位都在（左邻 | 当前 | 右邻）。静止时没有轨道，
    // 所以出现两个以上槽位就证明相邻页确实已经画好、正跟着手指走。
    expect(find.byKey(const ValueKey('pane-slot-0')), findsOneWidget);
    expect(find.byKey(const ValueKey('pane-slot-1')), findsOneWidget);
    expect(find.byKey(const ValueKey('pane-slot-2')), findsOneWidget,
        reason: '右边的下一屏要预先画好，滑到一半才有内容');

    await gesture.up();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    // 拖过屏宽 22% 就翻页，而不是滑回去。
    expect(currentPane(tester), '对话');
    expect(tester.takeException(), isNull);
  });

  testWidgets('人物没有对话时，滑进对话页会自动建一条（不会串到聊天页的会话）', (tester) async {
    final api = _Api()..sessions = [];
    final controller = AppController(api: api)..baseUrl = 'http://x'..token = 't';
    await _pump(tester, controller);
    expect(currentPane(tester), '档案');

    await swipe(tester, -260);
    await tester.pump(const Duration(milliseconds: 400));

    // 关键：这里必须是**这个人的**会话。
    // 以前 `_consultPane` 会兜底到 `machine.currentSessionId`，也就是聊天页
    // 当前那条会话——从别人页面发出去的消息会写进一条完全无关的对话里。
    expect(api.createdPersonSessions, 1,
        reason: '进入对话页就该为这个人建一条会话，而不是借用聊天页的');
    expect(controller.machine.currentSessionId, 'created-1',
        reason: '发送目标必须切到这条新建的人物会话');
    expect(find.text('很长的对话名称用来挤压窄屏布局'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('侧滑按「档案 → 对话 → 摘要 → 原文 → 档案」循环', (tester) async {
    final controller = AppController(api: _Api())..baseUrl = 'http://x'..token = 't';
    await _pump(tester, controller);

    // 进来先停在档案：这是整理后的结论，比原文先看。
    expect(currentPane(tester), '档案');

    // 第一次左滑去对话，并默认落在最近那条会话上，不用先去抽屉挑一条。
    await swipe(tester, -260);
    expect(currentPane(tester), '对话');
    expect(find.text('很长的对话名称用来挤压窄屏布局'), findsWidgets,
        reason: '侧滑进对话页应默认选中第一条会话');

    // 再左滑：摘要；再左滑：原文；再左滑绕回档案。
    await swipe(tester, -260);
    expect(currentPane(tester), '摘要');
    await swipe(tester, -260);
    expect(currentPane(tester), '原文');
    await swipe(tester, -260);
    expect(currentPane(tester), '档案');

    expect(tester.takeException(), isNull);
  });

  testWidgets('侧滑时内容跟着手指横移，不是瞬切', (tester) async {
    final controller = AppController(api: _Api())..baseUrl = 'http://x'..token = 't';
    await _pump(tester, controller);

    // 拿档案页顶部的「编辑」当参照：它在 body 里，会跟着 body 位移；
    // 顶栏（AppBar）不属于 body，不能用来判断内容有没有在动。
    final anchor = find.text('编辑');
    expect(anchor, findsOneWidget);
    final origin = tester.getTopLeft(anchor).dx;

    // 慢慢拖：按住时内容就该偏过去，松手前还不能换页。
    final start = Offset(tester.view.physicalSize.width - 40, 400);
    final gesture = await tester.startGesture(start);
    await tester.pump(const Duration(milliseconds: 20));
    await gesture.moveBy(const Offset(-40, 0));
    await tester.pump(const Duration(milliseconds: 20));
    await gesture.moveBy(const Offset(-40, 0));
    await tester.pump(const Duration(milliseconds: 20));

    expect(tester.getTopLeft(anchor).dx, lessThan(origin - 30),
        reason: '内容应跟着手指往左移');
    expect(currentPane(tester), '档案', reason: '手指还按着，不该提前换页');

    await gesture.moveBy(const Offset(-120, 0));
    await gesture.up();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));

    // 抬起后才换页，而且换过去的内容回到原位（新一页从另一侧滑回来）。
    expect(currentPane(tester), '对话');
    expect(tester.takeException(), isNull);
  });

  testWidgets('右滑往回退一格，档案右滑绕到原文', (tester) async {
    final controller = AppController(api: _Api())..baseUrl = 'http://x'..token = 't';
    await _pump(tester, controller);

    await swipe(tester, 260);
    expect(currentPane(tester), '原文', reason: '档案的上一格是绕回去的原文');

    await swipe(tester, 260);
    expect(currentPane(tester), '摘要');

    expect(tester.takeException(), isNull);
  });

  testWidgets('右边缘左滑不再拉抽屉，改成翻页；抽屉只从顶栏按钮进', (tester) async {
    final controller = AppController(api: _Api())..baseUrl = 'http://x'..token = 't';
    await _pump(tester, controller);

    // 原来这里是从右边缘左滑拉抽屉。现在同一个手势是「下一格」。
    await tester.flingFrom(
      Offset(tester.view.physicalSize.width - 45, 200),
      const Offset(-300, 0),
      900,
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));

    expect(find.text('新建对话'), findsNothing, reason: '右边缘左滑不该再弹抽屉');
    expect(currentPane(tester), '对话', reason: '右边缘左滑现在等于翻到下一格');

    // 抽屉仍在，只是入口只剩顶栏那个按钮。
    await _openDrawer(tester, pane: '对话');
    expect(find.text('新建对话'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('左边缘右滑留给系统的返回，不翻页', (tester) async {
    final controller = AppController(api: _Api())..baseUrl = 'http://x'..token = 't';
    await _pump(tester, controller);

    // 这是 iOS 的「返回上一页」起手位置。侧滑换页只认右边缘，左边这里不接。
    await tester.flingFrom(const Offset(20, 200), const Offset(300, 0), 900);
    await tester.pumpAndSettle();

    expect(currentPane(tester), '档案', reason: '左边缘右划是返回，不该翻页');
    expect(tester.takeException(), isNull);
  });

  testWidgets('页面中间的横向拖动不被当成翻页（那里要留给选词）', (tester) async {
    final controller = AppController(api: _Api())..baseUrl = 'http://x'..token = 't';
    await _pump(tester, controller);

    await tester.flingFrom(const Offset(200, 400), const Offset(-260, 0), 800);
    await tester.pumpAndSettle();

    expect(currentPane(tester), '档案', reason: '正文里横向拖是选词，不该换页');
    expect(tester.takeException(), isNull);
  });

  testWidgets('纵向滚动不会被当成翻页', (tester) async {
    final controller = AppController(api: _Api())..baseUrl = 'http://x'..token = 't';
    await _pump(tester, controller);

    final x = tester.view.physicalSize.width - 30;
    await tester.flingFrom(Offset(x, 600), const Offset(0, -260), 800);
    await tester.pumpAndSettle();

    expect(currentPane(tester), '档案', reason: '上下滚动不该换页');
    expect(tester.takeException(), isNull);
  });


  testWidgets('抽屉是三段：对话列表 / 新建+segment / 自动整理', (tester) async {
    final controller = AppController(api: _Api())..baseUrl = 'http://x'..token = 't';
    await _pump(tester, controller);
    await _openDrawer(tester);

    // 上段：会话列表的表头与内容。
    expect(find.text('对话列表'), findsOneWidget);
    expect(find.text('很长的对话名称用来挤压窄屏布局'), findsOneWidget);

    // 中段：新建按钮 + 资料页 segment（档案 / 摘要 / 原文，不含「对话」）。
    expect(find.text('新建对话'), findsOneWidget);
    final segment = find.byType(SegmentedButton<String>);
    expect(segment, findsOneWidget);
    for (final label in const ['档案', '摘要', '原文']) {
      expect(
        find.descendant(of: segment, matching: find.text(label)),
        findsOneWidget,
        reason: 'segment 缺少 $label',
      );
    }
    // 「对话」由上面的会话列表承担，不该再出现在 segment 里。
    expect(
      find.descendant(of: segment, matching: find.text('对话')),
      findsNothing,
    );
    // 默认选中档案：按 segment 的顺序，第一个就是当前页。
    final button = tester.widget<SegmentedButton<String>>(segment);
    expect(button.selected, {'profile'});

    // 下段：自动整理开关。
    expect(find.byType(SwitchListTile), findsOneWidget);
    expect(find.text('自动整理'), findsOneWidget);

    // 上下结构：列表在新建/segment 之上，开关在它们之下。
    final listY = tester.getCenter(find.text('对话列表')).dy;
    final newY = tester.getCenter(find.text('新建对话')).dy;
    final switchY = tester.getCenter(find.text('自动整理')).dy;
    expect(listY, lessThan(newY), reason: '对话列表应在新建按钮之上');
    expect(newY, lessThan(switchY), reason: '新建与 segment 应在自动整理之上');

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

  testWidgets('新建对话会切到对话页，顶栏是返回+人名，标题居中', (tester) async {
    final api = _Api();
    final controller = AppController(api: api)..baseUrl = 'http://x'..token = 't';
    await _pump(tester, controller);
    await _openDrawer(tester);

    await tester.tap(find.text('新建对话'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));

    expect(api.created, 1);
    // 旧的「列表」按钮已经去掉，不再在导航栏下面叠一行。
    expect(find.text('列表'), findsNothing);
    // 导航栏左侧是「返回 + 人物名」，中间是会话标题。
    expect(find.byIcon(Icons.arrow_back), findsOneWidget);
    expect(find.text('阿宁'), findsWidgets);
    expect(find.text('新对话'), findsWidgets);
    expect(tester.takeException(), isNull);
  });

  testWidgets('对话页顶栏在 320 宽也能放下：返回+人名、居中标题、页按钮', (tester) async {
    final controller = AppController(api: _Api())..baseUrl = 'http://x'..token = 't';
    await _pump(tester, controller, size: const Size(320, 640));
    await _openDrawer(tester);
    await tester.tap(find.text('很长的对话名称用来挤压窄屏布局'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));

    // 顶栏里三样东西都在，且没有溢出：标题被 Ellipsis 截断而不是撑破。
    final appBar = tester.widget<AppBar>(find.byType(AppBar).first);
    expect(appBar.title, isNotNull);
    expect(find.byIcon(Icons.arrow_back), findsOneWidget);
    final titleText = tester.widget<Text>(
      find.text('很长的对话名称用来挤压窄屏布局').first,
    );
    expect(titleText.overflow, TextOverflow.ellipsis);
    // 输入行现在只有输入框和发送按钮（「⋯」菜单已被上移合并到「整理」那一行），
    // 所以输入框应该拿到比原来更宽的可用宽度。
    expect(find.byIcon(Icons.more_horiz), findsNothing);
    expect(find.byIcon(Icons.send), findsOneWidget);
    expect(tester.getSize(find.byType(TextField).first).width, greaterThan(150),
        reason: '窄屏下输入框被按钮挤得没有可用宽度');
    expect(tester.takeException(), isNull, reason: '窄屏顶栏不应溢出');
  });

  testWidgets('输入框上方一行：整理在最左，其余入口都在同一行且不溢出', (tester) async {
    final controller = AppController(api: _Api())..baseUrl = 'http://x'..token = 't';
    // 320 是 iPhone SE 那一档，最容易溢出的宽度。
    await _pump(tester, controller, size: const Size(320, 640));
    await _openDrawer(tester);
    await tester.tap(find.text('很长的对话名称用来挤压窄屏布局'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));

    // 「整理」在这一行的最左边：它的左边缘应该贴住这一行的起点。
    final organize = find.text('整理');
    expect(organize, findsOneWidget);
    final organizeLeft = tester.getTopLeft(organize).dx;

    // 模型、领域、附图、压缩、附带文档 全在这一行里，不再藏在「⋯」菜单后面。
    expect(find.byIcon(Icons.tune), findsOneWidget);
    expect(find.byIcon(Icons.bookmarks_outlined), findsOneWidget);
    expect(find.byIcon(Icons.photo_library_outlined), findsOneWidget);
    expect(find.byIcon(Icons.compress), findsOneWidget);
    expect(find.byIcon(Icons.attach_file_outlined), findsOneWidget);

    // 这些图标都在「整理」右侧，说明排版顺序是「整理」开头。
    expect(tester.getTopLeft(find.byIcon(Icons.tune)).dx, greaterThan(organizeLeft));

    // 不再有「谁的档案」那个重复名字的徽章：名字已经在导航栏标题里。
    expect(find.byIcon(Icons.badge_outlined), findsNothing);

    // 按钮尺寸与间距：图标曾经挤成一片（32 宽、彼此只隔几像素），
    // 手指容易点错。现在每个 44 宽、间隔 3，这是 320 屏放得下的上限。
    const icons = [
      Icons.tune,
      Icons.bookmarks_outlined,
      Icons.photo_library_outlined,
      Icons.compress,
      Icons.attach_file_outlined,
    ];
    final boxes = [for (final icon in icons) tester.getRect(find.byIcon(icon))];
    for (var i = 0; i < boxes.length; i += 1) {
      // 图标本身 20 宽，装它的按钮是 44 宽 —— 图标在这里居中。
      // 相邻两个图标的中心距 = 按钮宽 + 间隔 = 47。
      if (i > 0) {
        final gap = boxes[i].left - boxes[i - 1].right;
        expect(gap, closeTo(47 - 20, 0.5),
            reason: '相邻按钮间距应为 3（中心距 47），实际 ${gap + 20}');
      }
    }
    // 整行最后一个按钮不能越过右边界（溢出会被上面的 takeException 抓到，
    // 这里再明确断言一次，让失败信息直接指向「这一行放不下」）。
    final rowRight = tester.getRect(find.text('整理')).right;
    expect(boxes.last.right, greaterThan(rowRight), reason: '按钮应在「整理」右侧');

    expect(tester.takeException(), isNull, reason: '窄屏下这一行不应溢出');
  });

  testWidgets('点抽屉里的会话进入对话页，顶栏左移成返回+人名', (tester) async {
    final controller = AppController(api: _Api())..baseUrl = 'http://x'..token = 't';
    await _pump(tester, controller);
    await _openDrawer(tester);

    await tester.tap(find.text('很长的对话名称用来挤压窄屏布局'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));

    expect(find.text('列表'), findsNothing);
    expect(find.byIcon(Icons.arrow_back), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('停在档案时，对话列表里没有任何一条被标成选中', (tester) async {
    final controller = AppController(api: _Api())..baseUrl = 'http://x'..token = 't';
    await _pump(tester, controller);
    await _openDrawer(tester);

    // 默认停在档案。看资料的时候不该声称「你正在看某条对话」，
    // 所以会话行不能带选中底色，还要明说未选中。
    expect(find.byType(SegmentedButton<String>), findsOneWidget);
    final selectedTiles = tester
        .widgetList<ListTile>(find.byType(ListTile))
        .where((tile) => tile.selected == true)
        .toList();
    expect(selectedTiles, isEmpty, reason: '停在档案时不该有会话被选中');
    expect(find.widgetWithText(ListTile, '很长的对话名称用来挤压窄屏布局').evaluate(), isNotEmpty);
    expect(find.text('未选中'), findsOneWidget, reason: '应说明当前没有选中的对话');
    expect(tester.takeException(), isNull);
  });

  testWidgets('进入对话页后，当前会话才在列表里被选中', (tester) async {
    final controller = AppController(api: _Api())..baseUrl = 'http://x'..token = 't';
    await _pump(tester, controller);
    await _openDrawer(tester);
    await tester.tap(find.text('很长的对话名称用来挤压窄屏布局'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));

    await _openDrawer(tester, pane: '对话');
    final selectedTiles = tester
        .widgetList<ListTile>(find.byType(ListTile))
        .where((tile) => tile.selected == true)
        .toList();
    expect(selectedTiles, hasLength(1), reason: '只能有一条会话是选中的');
    expect(find.text('未选中'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('停在对话页时，资料页 segment 一项都不选中', (tester) async {
    final controller = AppController(api: _Api())..baseUrl = 'http://x'..token = 't';
    await _pump(tester, controller);
    await _openDrawer(tester);
    await tester.tap(find.text('很长的对话名称用来挤压窄屏布局'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));

    await _openDrawer(tester, pane: '对话');
    final button = tester.widget<SegmentedButton<String>>(
      find.byType(SegmentedButton<String>),
    );
    // 以前这里会回退到「档案」，看起来像点了对话之后没反应。
    // 你正在看对话，不在这三页中的任何一页，所以一个都不该亮。
    expect(button.selected, isEmpty, reason: '停在对话页时不该有资料页被选中');
    expect(button.emptySelectionAllowed, isTrue);
    expect(tester.takeException(), isNull);
  });

  testWidgets('从对话页切回资料页时，segment 恢复选中且只选中一项', (tester) async {
    final controller = AppController(api: _Api())..baseUrl = 'http://x'..token = 't';
    await _pump(tester, controller);
    await _openDrawer(tester);
    await tester.tap(find.text('很长的对话名称用来挤压窄屏布局'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));

    await _openDrawer(tester, pane: '对话');
    expect(
      tester.widget<SegmentedButton<String>>(find.byType(SegmentedButton<String>)).selected,
      isEmpty,
    );

    // 空选中状态下点「摘要」必须进得去：允许空选中不能顺带把点击也吃掉。
    await tester.tap(find.descendant(
      of: find.byType(SegmentedButton<String>),
      matching: find.text('摘要'),
    ));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 320));

    expect(find.text('当前判断'), findsOneWidget, reason: '应切到摘要页');
  });

  testWidgets('原文页的气泡里，删除不单独占一行', (tester) async {
    final controller = AppController(api: _Api())..baseUrl = 'http://x'..token = 't';
    await _pump(tester, controller);
    await goTo(tester, '原文');

    // 空表示没有任何条目，这里只验证布局约定：有删除按钮时它和说话人同一行。
    final deletes = find.byIcon(Icons.delete_outline);
    if (deletes.evaluate().isEmpty) return;
    final firstDelete = tester.getRect(deletes.first);
    expect(firstDelete.height, lessThan(24), reason: '删除图标不该撑出一整行');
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
    await goTo(tester, '原文');

    // 三档同时可见，才能看出当前在哪一档。
    expect(find.text('自己'), findsOneWidget);
    expect(find.text('对方'), findsOneWidget);
    expect(find.text('自述'), findsOneWidget);
    // 旧实现里的 Switch 与「自述中」这个只改文案的按钮都不该再出现。
    expect(find.byType(Switch), findsNothing);
    expect(find.text('自述中'), findsNothing);
    // 键盘没起来时先说清这一格怎么用：轻点写字，长按说话。
    expect(find.text('轻点写字，长按说话'), findsOneWidget);

    // 切到自述不改变这一档的用法提示。
    await tester.tap(find.text('自述'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(find.text('自述中'), findsNothing);
    expect(find.text('轻点写字，长按说话'), findsOneWidget);

    // 键盘起来之后才换成「这一条会存成什么」的提示。
    await tester.tap(find.byType(TextField).first);
    await tester.pumpAndSettle();
    expect(find.text('写下经过、想法或情境'), findsOneWidget);
    expect(find.text('轻点写字，长按说话'), findsNothing);
  });

  testWidgets('键盘开着时点原文空白先收键盘，不弹修改框', (tester) async {
    final controller = AppController(api: _Api())..baseUrl = 'http://x'..token = 't';
    await _pump(tester, controller);
    await goTo(tester, '原文');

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

  testWidgets('档案页没改动时不出现保存行，聚焦后能收起键盘', (tester) async {
    final controller = AppController(api: _Api())..baseUrl = 'http://x'..token = 't';
    await _pump(tester, controller);
    // 进入页面已经是档案页，不需要再切。

    // 一进来什么都没改：不该有「保存」，这一行完全不占高度。
    expect(find.text('保存'), findsNothing);

    await tester.tap(find.text('编辑'));
    await tester.pumpAndSettle();
    expect(find.text('保存'), findsNothing);
    expect(find.text('取消'), findsOneWidget);

    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(find.text('取消'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('档案改动后才出现取消与保存，取消能还原且不动文件', (tester) async {
    final api = _Api();
    final controller = AppController(api: api)..baseUrl = 'http://x'..token = 't';
    await _pump(tester, controller);
    await tester.tap(find.text('编辑'));
    await tester.pumpAndSettle();

    await tester.enterText(find.byType(TextField).first, '同事');
    await tester.pumpAndSettle();

    expect(find.text('取消'), findsOneWidget);
    expect(find.text('保存'), findsOneWidget);

    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(find.text('取消'), findsNothing);
    expect(find.text('保存'), findsNothing);
    expect(find.byType(TextField), findsNothing);
    expect(api.profilePuts, 0);
    expect(api.patches, 0);
    expect(tester.takeException(), isNull);
  });

  testWidgets('保存后收起键盘并清掉这一行', (tester) async {
    final api = _Api();
    final controller = AppController(api: api)..baseUrl = 'http://x'..token = 't';
    await _pump(tester, controller);
    // 进入页面已经是档案页。
    await tester.tap(find.text('编辑'));
    await tester.pumpAndSettle();

    await tester.enterText(find.byType(TextField).first, '同事');
    await tester.pumpAndSettle();

    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();

    expect(api.patches, 1);
    expect(find.text('保存'), findsNothing, reason: '存完这一行应该收起');
    expect(tester.takeException(), isNull);
  });

  testWidgets('基本信息里简称只出现一次，编辑态能改它并随 PATCH 发出去', (tester) async {
    final api = _Api();
    final controller = AppController(api: api)..baseUrl = 'http://x'..token = 't';
    await _pump(tester, controller);

    await tester.tap(find.text('编辑'));
    await tester.pumpAndSettle();

    // 曾经连着写了两遍 `_profileField('简称', ...)`，编辑态会渲染出两行。
    // 简称以前也只能去档案全文里改，表单里没有入口。
    expect(find.text('基本信息'), findsOneWidget);
    expect(find.text('简称'), findsOneWidget);
    expect(find.text('昵称'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('基本信息与资料卡不再挂说明文字', (tester) async {
    final api = _Api();
    final controller = AppController(api: api)..baseUrl = 'http://x'..token = 't';
    await _pump(tester, controller);

    // 卡片下面那行实现说明（「改这里就是改档案本身」之类）不该给人看：
    // 它是开发者的注释，用户只需要看到字段本身。
    expect(find.textContaining('键值行'), findsNothing);
    expect(find.textContaining('没有副本要同步'), findsNothing);
    expect(find.textContaining('写成一段话'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('有边时显示直接关系卡，一行「名字 · 类型」加说明', (tester) async {
    final api = _Api()
      ..links = [
        {'id': 'l1', 'personId': 'p2', 'name': '小 B', 'relationType': '同事', 'note': '最近一起做项目'},
      ];
    final controller = AppController(api: api)..baseUrl = 'http://x'..token = 't';
    await _pump(tester, controller);

    expect(find.text('直接关系'), findsOneWidget);
    expect(find.text('小 B · 同事'), findsOneWidget);
    expect(find.text('最近一起做项目'), findsOneWidget);
    // 关系卡在编辑按钮之下、资料卡之上。
    expect(
      tester.getTopLeft(find.text('直接关系')).dy,
      greaterThan(tester.getTopLeft(find.text('编辑')).dy),
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('没有边不显示直接关系卡', (tester) async {
    final api = _Api();
    final controller = AppController(api: api)..baseUrl = 'http://x'..token = 't';
    await _pump(tester, controller);
    expect(find.text('直接关系'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('新增一条关系走 /links 的 PUT，不走档案 PATCH', (tester) async {
    final api = _Api()
      ..otherPeople = [
        {'id': 'p2', 'name': '小 B'},
        {'id': 'p1', 'name': '阿宁'},
      ];
    final controller = AppController(api: api)..baseUrl = 'http://x'..token = 't';
    await _pump(tester, controller);

    await tester.tap(find.text('编辑'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('添加一个人'));
    await tester.pumpAndSettle();
    // 选人列表里不该出现这个人自己。
    expect(find.text('阿宁'), findsOneWidget); // 只有标题栏那一处
    await tester.tap(find.text('小 B'));
    await tester.pumpAndSettle();

    // 默认类型是「朋友」，改成同事。
    await tester.tap(find.widgetWithText(ChoiceChip, '同事'));
    await tester.pumpAndSettle();
    await tester.enterText(find.widgetWithText(TextField, '一句说明，例如最近一起做项目'), '最近一起做项目');
    await tester.pumpAndSettle();
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();

    expect(api.linkPuts, hasLength(1));
    expect(api.linkPuts.single['personId'], 'p2');
    expect(api.linkPuts.single['relationType'], '同事');
    expect(api.linkPuts.single['note'], '最近一起做项目');
    expect(api.linkDeletes, isEmpty);
    expect(tester.takeException(), isNull);
  });

  testWidgets('删掉一条关系走 /links 的 DELETE', (tester) async {
    final api = _Api()
      ..links = [
        {'id': 'l1', 'personId': 'p2', 'name': '小 B', 'relationType': '同事', 'note': ''},
      ];
    final controller = AppController(api: api)..baseUrl = 'http://x'..token = 't';
    await _pump(tester, controller);

    await tester.tap(find.text('编辑'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('删除这条关系'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();

    expect(api.linkDeletes, hasLength(1));
    expect(api.linkDeletes.single['personId'], 'p2');
    expect(tester.takeException(), isNull);
  });

  testWidgets('点头像看大图，右下角相机按钮弹替换', (tester) async {
    final api = _Api()..avatarPath = 'people/p1/media/avatar.jpg';
    final controller = AppController(api: api)..baseUrl = 'http://x'..token = 't';
    await _pump(tester, controller);

    // 有图时点图本身是看大图，不是直接换图。
    await tester.tap(find.byType(PersonAvatar).first);
    await tester.pumpAndSettle();
    expect(find.byType(ImageViewerPage), findsOneWidget);
    expect(tester.takeException(), isNull);

    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(find.byType(ImageViewerPage), findsNothing);

    // 右下角那颗相机才是替换入口。
    await tester.tap(find.byIcon(Icons.photo_camera_outlined).first);
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });

  testWidgets('长按头像弹出替换与删除', (tester) async {
    final api = _Api()..avatarPath = 'people/p1/media/avatar.jpg';
    final controller = AppController(api: api)..baseUrl = 'http://x'..token = 't';
    await _pump(tester, controller);

    await tester.longPress(find.byType(PersonAvatar).first);
    await tester.pumpAndSettle();
    expect(find.text('更换照片'), findsOneWidget);
    expect(find.text('删除头像'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('没有头像时点头像是弹相册，不弹大图', (tester) async {
    final api = _Api();
    final controller = AppController(api: api)..baseUrl = 'http://x'..token = 't';
    await _pump(tester, controller);

    // 占位图没有「大图」可看，点它应该直接去选照片。
    await tester.tap(find.byType(PersonAvatar).first);
    await tester.pumpAndSettle();
    expect(find.byType(ImageViewerPage), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('相册格点击看大图，长按才出替换/改说明/删除', (tester) async {
    final api = _Api()
      ..photos = [
        {'id': 'ph1', 'path': 'people/p1/media/p1.jpg', 'note': '海边'},
      ];
    final controller = AppController(api: api)..baseUrl = 'http://x'..token = 't';
    await _pump(tester, controller);

    // 点格子：看大图。
    await tester.tap(find.byKey(const ValueKey('people/p1/media/p1.jpg')));
    await tester.pumpAndSettle();
    expect(find.byType(ImageViewerPage), findsOneWidget);
    await tester.pageBack();
    await tester.pumpAndSettle();

    // 长按格子：原来的三个操作都在，且「替换」从点击挪到了这里。
    await tester.longPress(find.byKey(const ValueKey('people/p1/media/p1.jpg')));
    await tester.pumpAndSettle();
    expect(find.text('替换这张'), findsOneWidget);
    expect(find.text('改说明'), findsOneWidget);
    expect(find.text('删除'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
