import 'package:aiclaw_mobile/src/api_client.dart';
import 'package:aiclaw_mobile/src/app_controller.dart';
import 'package:aiclaw_mobile/ui/ai_theme.dart';
import 'package:aiclaw_mobile/ui/people_list_page.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 只回答人物列表读到的接口。
class _Api extends ApiClient {
  _Api({this.people = const []});

  List<Map<String, Object?>> people;
  int listCalls = 0;

  @override
  Future<Map<String, Object?>> getJson(Uri uri, {String token = ''}) async {
    if (uri.path.endsWith('/api/people')) {
      listCalls += 1;
      return {'people': people};
    }
    return const {};
  }
}

const _twoPeople = [
  {
    'id': 'p1',
    'name': '阿宁',
    'preview': '他说过不想再被否定了',
    'updatedAt': '2026-01-02T00:00:00.000Z',
    'nicknames': ['宁宁'],
  },
  {
    'id': 'p2',
    'name': '老周',
    'preview': '空',
    'updatedAt': '2026-01-01T00:00:00.000Z',
    'nicknames': <Object?>[],
  },
];

Future<void> _pump(
  WidgetTester tester,
  AppController controller, {
  Size size = const Size(400, 900),
  bool embedded = false,
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  await tester.pumpWidget(MaterialApp(
    theme: aiTheme(controller),
    home: PeopleListPage(controller: controller, embedded: embedded),
  ));
  await tester.pumpAndSettle();
}

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  for (final size in const [Size(320, 640), Size(400, 900)]) {
    testWidgets('人物首页在 ${size.width.toInt()} 宽不出溢出', (tester) async {
      final controller = AppController(api: _Api(people: _twoPeople))
        ..baseUrl = 'http://x'
        ..token = 't';
      await _pump(tester, controller, size: size);

      final error = tester.takeException();
      expect(error, isNull, reason: '窄屏出现布局溢出：$error');
      expect(find.text('阿宁'), findsOneWidget);
      expect(find.text('老周'), findsOneWidget);
    });
  }

  testWidgets('顶部左侧是大标题「人物」，排序与新建都在右侧', (tester) async {
    final controller = AppController(api: _Api(people: _twoPeople))
      ..baseUrl = 'http://x'
      ..token = 't';
    await _pump(tester, controller);

    // 和其它首页一致：左边说这是哪一页，右边放这一页能做的事。
    // 字号也必须一致——人物页是唯一自绘顶栏，曾经写成 titleMedium（16），
    // 比「会话」「心得」的 AppBar 标题（18）小两号，切页时像换了套字体。
    final title = find.text('人物');
    expect(title, findsOneWidget);
    final style = tester.widget<Text>(title).style!;
    expect(style.fontSize, AiFont.title,
        reason: '人物标题应与其它首页的 AppBar 标题同档（AiFont.title）');

    final sort = find.byIcon(Icons.schedule);
    final create = find.byIcon(Icons.person_add_alt);
    expect(sort, findsOneWidget);
    expect(create, findsOneWidget);

    // 标题在最左，排序和新建挤在右侧，三者同一行（垂直中线一致）。
    final titleRect = tester.getRect(title);
    final sortRect = tester.getRect(sort);
    final createRect = tester.getRect(create);
    expect(sortRect.left, greaterThan(titleRect.right),
        reason: '「最近」应该在标题右侧，不再占着左上角');
    expect(sortRect.center.dx, lessThan(createRect.center.dx),
        reason: '排序在新建左边');
    expect((titleRect.center.dy - sortRect.center.dy).abs(), lessThan(8),
        reason: '标题与右侧动作应在同一行');
  });

  testWidgets('排序在最右两个动作里靠左：新建是行末那颗按钮', (tester) async {
    final controller = AppController(api: _Api(people: _twoPeople))
      ..baseUrl = 'http://x'
      ..token = 't';
    await _pump(tester, controller);

    final screenWidth = tester.view.physicalSize.width / tester.view.devicePixelRatio;
    final createRect = tester.getRect(find.byIcon(Icons.person_add_alt));
    // 新建按钮贴着右边（图标本身在内边距里，离屏幕右边缘 16 上下）。
    expect(screenWidth - createRect.right, lessThanOrEqualTo(20));
  });

  testWidgets('嵌入式列表也不再自己起一个标题栏', (tester) async {
    final controller = AppController(api: _Api(people: _twoPeople))
      ..baseUrl = 'http://x'
      ..token = 't';
    await _pump(tester, controller, embedded: true);

    // 平板左栏外面已经有「文档 / 人物 / 心得」页签，这里不该再出现「人物」。
    expect(find.text('人物'), findsNothing);
    expect(find.text('阿宁'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('列表用卡片，不是默认的 ListTile 行', (tester) async {
    final controller = AppController(api: _Api(people: _twoPeople))
      ..baseUrl = 'http://x'
      ..token = 't';
    await _pump(tester, controller);

    // ListTile 的默认高度会把三行内容摊得很散，换成自绘卡片逐项排。
    expect(find.byType(ListTile), findsNothing);
    expect(find.byType(InkWell), findsWidgets);
  });

  testWidgets('卡片间距紧凑：两张卡片的间隙不超过 16', (tester) async {
    final controller = AppController(api: _Api(people: _twoPeople))
      ..baseUrl = 'http://x'
      ..token = 't';
    await _pump(tester, controller);

    final first = tester.getRect(find.ancestor(
      of: find.text('阿宁'),
      matching: find.byType(Material),
    ).first);
    final second = tester.getRect(find.ancestor(
      of: find.text('老周'),
      matching: find.byType(Material),
    ).first);
    // 卡片内边距比卡片间距大，视觉上才会「成组」（design/01 三·4）。
    final gap = second.top - first.bottom;
    expect(gap, lessThanOrEqualTo(16), reason: '列表间距过大，浪费空间：$gap');
    expect(gap, greaterThan(0), reason: '卡片应彼此分开：$gap');
  });

  testWidgets('别称和首字头像都显示出来', (tester) async {
    final controller = AppController(api: _Api(people: _twoPeople))
      ..baseUrl = 'http://x'
      ..token = 't';
    await _pump(tester, controller);

    expect(find.text('又名 宁宁'), findsOneWidget);
    // 首字头像：阿宁 → 「阿」，老周 → 「老」。
    expect(find.text('阿'), findsOneWidget);
    expect(find.text('老'), findsOneWidget);
  });

  testWidgets('空列表给出三行空状态，不是一句「还没有人」', (tester) async {
    final controller = AppController(api: _Api())
      ..baseUrl = 'http://x'
      ..token = 't';
    await _pump(tester, controller);

    expect(find.text('还没有人'), findsOneWidget);
    expect(find.textContaining('新建一个人'), findsOneWidget);
    expect(find.byIcon(Icons.people_outline), findsOneWidget);
  });

  testWidgets('排序菜单列出两个选项，当前那个打勾', (tester) async {
    final api = _Api(people: _twoPeople);
    final controller = AppController(api: api)
      ..baseUrl = 'http://x'
      ..token = 't';
    await _pump(tester, controller);

    expect(find.text('最近'), findsOneWidget);
    await tester.tap(find.text('最近'));
    await tester.pumpAndSettle();

    // 两个选项同时可见，当前「最近」打勾——不是「点一下换一个词」。
    expect(find.text('按称呼'), findsOneWidget);
    expect(find.byIcon(Icons.check), findsOneWidget);

    await tester.tap(find.text('按称呼'));
    await tester.pumpAndSettle();
    expect(api.listCalls, 2, reason: '切换排序应重新请求，而不是本地乱序');
    // 菜单收起后，按钮上的字跟着当前排序。
    expect(find.text('按称呼'), findsOneWidget);
  });

  test('token 层：三套主题的槽位都填满，不留 M3 回退值', () {
    // design/02 记过的高严重度 bug：只填 8 个必填槽位时，M3 会把
    // outline 回退成 onSurface（分割线=正文色）、surfaceContainerLow 回退成
    // surface（卡片=背景色）。这里逐主题断言它们真的不相等。
    for (final themeId in const ['light', 'daylight', 'monochrome']) {
      final controller = AppController()..themeId = themeId;
      final scheme = aiTheme(controller).colorScheme;

      expect(scheme.outline, isNot(scheme.onSurface),
          reason: '$themeId: 分割线不能等于正文色');
      expect(scheme.outlineVariant, isNot(scheme.onSurface),
          reason: '$themeId: 分割线不能等于正文色');
      expect(scheme.surfaceContainerLow, isNot(scheme.surface),
          reason: '$themeId: 卡片不能等于页面底色');
      expect(scheme.primaryContainer, isNot(scheme.primary),
          reason: '$themeId: 选中态不能是纯主色');
      expect(scheme.onPrimaryContainer, isNot(scheme.onPrimary),
          reason: '$themeId: 浅主色底上的字不能直接用主色上的字');
    }
  });

  test('token 层：muted / success / warning 从扩展里取，三套主题各有一份', () {
    for (final themeId in const ['light', 'daylight', 'monochrome']) {
      final controller = AppController()..themeId = themeId;
      final tokens = aiTheme(controller).extension<AiTokens>();
      expect(tokens, isNotNull, reason: '$themeId 没挂 AiTokens');
      expect(tokens!.muted, isNot(tokens.success));
      expect(tokens.success, isNot(tokens.warning));
    }
  });

  test('token 层：圆角与间距都是 8 点网格上的四档', () {
    expect([AiRadius.small, AiRadius.button, AiRadius.card, AiRadius.sheet],
        [4, 8, 12, 20]);
    expect([AiSpace.s1, AiSpace.s2, AiSpace.s3, AiSpace.s4], [8, 16, 24, 32]);
  });
}
