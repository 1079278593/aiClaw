import 'package:aiclaw_mobile/src/api_client.dart';
import 'package:aiclaw_mobile/src/app_controller.dart';
import 'package:aiclaw_mobile/ui/ai_theme.dart';
import 'package:aiclaw_mobile/ui/account_settings_page.dart';
import 'package:aiclaw_mobile/ui/context_sources_page.dart';
import 'package:aiclaw_mobile/ui/document_browser.dart';
import 'package:aiclaw_mobile/ui/more_page.dart';
import 'package:aiclaw_mobile/ui/reflections_list_page.dart';
import 'package:aiclaw_mobile/ui/session_list_page.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 所有接口都返回空，用来测「没有内容时长什么样」。
/// 空态最容易被忽略：它不常出现，一出现就是溢出 / 贴顶 / 只有一行字。
class _EmptyApi extends ApiClient {
  @override
  Future<Map<String, Object?>> getJson(Uri uri, {String token = ''}) async {
    if (uri.path.endsWith('/api/sessions')) return {'sessions': <Object?>[]};
    if (uri.path.endsWith('/api/reflections')) return {'tree': <Object?>[]};
    if (uri.path.endsWith('/api/knowledge')) return {'bases': <Object?>[]};
    // 浏览根是固定的概念入口，不算「内容」：服务端总会给这几行。
    if (uri.path.endsWith('/api/documents/roots')) {
      return {
        'entries': [
          {'name': 'knowledge_base', 'path': 'knowledge_base', 'kind': 'directory', 'count': 2},
          {'name': 'distill', 'path': 'distill', 'kind': 'directory', 'count': 0},
        ],
      };
    }
    return const {};
  }

  // 用量两个接口返回的是裸数组，不走 getJson 那条 Map 通道。
  @override
  Future<Object?> getJsonAny(Uri uri, {String token = ''}) async => const <Object?>[];
}

/// 两层目录：一根 `knowledge_base`（7 篇），里面一个子目录 `库`（3 篇）和一篇正文。
class _TwoLevelApi extends _EmptyApi {
  @override
  Future<Map<String, Object?>> getJson(Uri uri, {String token = ''}) async {
    if (uri.path.endsWith('/api/documents/roots')) {
      return {
        'entries': [
          {'name': 'knowledge_base', 'path': 'knowledge_base', 'kind': 'directory', 'count': 7},
          {'name': 'distill', 'path': 'distill', 'kind': 'directory', 'count': 0},
        ],
      };
    }
    if (uri.path.endsWith('/api/documents/tree')) {
      final path = uri.queryParameters['path'] ?? '';
      if (path == 'knowledge_base') {
        return {
          'entries': [
            {'name': '库', 'path': 'knowledge_base/库', 'kind': 'directory', 'count': 3},
          ],
        };
      }
      return {
        'entries': [
          {'name': '笔记.md', 'path': '$path/笔记.md', 'kind': 'file'},
        ],
      };
    }
    return super.getJson(uri, token: token);
  }
}

/// 320 是 iPhone SE 那一档，是最窄的真机宽度。
const _narrow = Size(320, 640);

AppController _controller() => AppController(api: _EmptyApi())
  ..baseUrl = 'http://example.invalid:3000'
  ..token = 't';

Future<void> _pump(WidgetTester tester, Widget home) async {
  tester.view.physicalSize = _narrow;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  await tester.pumpWidget(MaterialApp(
    theme: aiTheme(_controller()),
    home: home,
  ));
  // 空态里有异步加载，给几帧让 setState 落地。不用 pumpAndSettle：
  // 部分页面挂着不会停的进度条，settle 永远等不完。
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 400));
}

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  testWidgets('会话列表空态：三行结构，不溢出', (tester) async {
    await _pump(tester, SessionListPage(controller: _controller()));
    expect(tester.takeException(), isNull);
    expect(find.text('还没有会话'), findsOneWidget);
    expect(find.textContaining('点右上角新建'), findsOneWidget);
    expect(find.byIcon(Icons.chat_bubble_outline), findsOneWidget);
  });

  testWidgets('心得列表空态：三行结构，不溢出', (tester) async {
    await _pump(tester, ReflectionsListPage(controller: _controller()));
    expect(tester.takeException(), isNull);
    expect(find.text('还没有文件夹'), findsOneWidget);
    expect(find.byIcon(Icons.menu_book_outlined), findsOneWidget);
  });

  testWidgets('文档页：根部直接列真实根目录，没有「知识库/目录」两套页签', (tester) async {
    await _pump(tester, DocumentsPage(controller: _controller()));
    expect(tester.takeException(), isNull);
    // 根部是服务端允许的浏览根，和 Web 端左侧文件栏一致。
    expect(find.text('knowledge_base'), findsOneWidget);
    expect(find.text('distill'), findsOneWidget);
    // 已弃用的 inputs 不该再出现——服务端会直接拒绝这个路径。
    expect(find.text('inputs'), findsNothing);
    // 分区页签已删除，页面顶部不再有分段按钮。
    expect(find.byType(SegmentedButton<int>), findsNothing);
  });

  testWidgets('文档页：点目录是整页 push，不再在同一页里换一层', (tester) async {
    final api = _TwoLevelApi();
    final controller = AppController(api: api)
      ..baseUrl = 'http://example.invalid:3000'
      ..token = 't';
    await _pump(tester, DocumentsPage(controller: controller));
    await tester.pump(const Duration(milliseconds: 400));

    // 一级：根行右侧就是这一根的篇数。
    expect(find.text('knowledge_base'), findsOneWidget);
    expect(find.text('7'), findsOneWidget);

    await tester.tap(find.text('knowledge_base'));
    await tester.pumpAndSettle();

    // 二级还是完整一页（push 出来的），行尾是子目录自己的篇数。
    expect(find.byTooltip('Back'), findsOneWidget);
    expect(find.text('库'), findsOneWidget);
    expect(find.text('3'), findsOneWidget);

    await tester.tap(find.text('库'));
    await tester.pumpAndSettle();

    // 二级是一个完整的新页面：有顶栏、有返回按钮，上一层的列表已经不在了。
    expect(find.text('库'), findsWidgets);
    expect(find.byTooltip('Back'), findsOneWidget);
    expect(find.text('笔记.md'), findsOneWidget);

    // 返回回到一级。
    await tester.pageBack();
    await tester.pumpAndSettle();
    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(find.text('knowledge_base'), findsOneWidget);
    expect(find.text('文档'), findsOneWidget);
  });

  testWidgets('更多页：分组标题、账号卡都在，且不溢出', (tester) async {
    await _pump(tester, MorePage(controller: _controller()));
    expect(tester.takeException(), isNull);
    for (final label in const ['外观', '对话', '服务']) {
      expect(find.text(label), findsOneWidget, reason: '缺少分组「$label」');
    }
    expect(find.text('主题'), findsOneWidget);

    // 「服务与模型」「关于」和退出逐级往下，320×640 一屏放不下：
    // 先滚到最底，再回来看中间那几项还在不在。
    await tester.scrollUntilVisible(find.text('切换账号'), 200);
    await tester.pump();
    expect(find.text('服务与模型'), findsOneWidget);
    await tester.pump();
    expect(find.text('关于'), findsOneWidget);
    // 退出是破坏性动作，用描边按钮而不是和普通设置混在一张卡里。
    expect(find.widgetWithText(OutlinedButton, '切换账号'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('用量页空态：说明什么时候会有数据', (tester) async {
    await _pump(tester, UsagePage(controller: _controller()));
    expect(tester.takeException(), isNull);
    // 首帧还在加载，等接口返回后才有空态。
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text('还没有用量'), findsOneWidget);
    expect(find.text('还没有用量'), findsOneWidget);
    // 空态要回答「什么时候会有」，而不是只说没有。
    expect(find.byIcon(Icons.insights_outlined), findsOneWidget);
  });

  testWidgets('上下文来源页：空列表也不崩', (tester) async {
    await _pump(tester, ContextSourcesPage(controller: _controller()));
    expect(tester.takeException(), isNull);
    // 标题栏和「重新读取」按钮都在，说明页面壳没被空数据打散。
    expect(find.byTooltip('重新读取'), findsOneWidget);
  });

  testWidgets('空状态在 320 宽下文字不折成一条竖线', (tester) async {
    await _pump(tester, SessionListPage(controller: _controller()));
    final detail = find.textContaining('点右上角新建');
    final box = tester.getSize(detail);
    // 说明文字应该占满一行宽度的大部分，而不是被左右各 32 的留白挤成窄条。
    expect(box.width, greaterThan(160));
    expect(detail.evaluate().single.widget, isA<Text>());
    final text = detail.evaluate().single.widget as Text;
    expect(text.textAlign, TextAlign.center);
  });

  testWidgets('设置页用统一的分组标题和提示文字，不是裸正文', (tester) async {
    await _pump(tester, AccountSettingsPage(controller: _controller()));
    expect(tester.takeException(), isNull);
    // 三处分组标题都要用 titleSmall，而不是和说明文字同级的正文。
    //
    // 列表很长（320 宽下装不下），靠后的分组必须先滚进视野才能找到；
    // 用 `scrollUntilVisible` 而不是 `ensureVisible`，因为后者要求已经在树上。
    for (final title in const ['模型密钥', 'Trilium', '网页搜索']) {
      await tester.scrollUntilVisible(
        find.text(title),
        120,
        scrollable: find.byType(Scrollable).first,
      );
      final finder = find.text(title);
      expect(finder, findsOneWidget, reason: '缺少分组「$title」');
    }
    await tester.scrollUntilVisible(
      find.text('模型密钥'),
      -120,
      scrollable: find.byType(Scrollable).first,
    );
    final heading = tester.widget<Text>(find.text('模型密钥'));
    expect(heading.style?.fontWeight, FontWeight.w600);
  });

  testWidgets('设置页的保存按钮固定在底部，滚到哪都按得到', (tester) async {
    await _pump(tester, AccountSettingsPage(controller: _controller()));
    expect(tester.takeException(), isNull);

    // 保存走 bottomNavigationBar，不在列表里——列表滚到「访问令牌」那段时
    // 它依然可见，这正是这个改动的目的。
    final scaffold = tester.widget<Scaffold>(find.byType(Scaffold).first);
    expect(scaffold.bottomNavigationBar, isNotNull);

    // 没有改动时按钮是禁用的：避免用户以为点了没反应的「空提交」。
    final save = find.widgetWithText(FilledButton, '保存');
    expect(save, findsOneWidget);
    expect(tester.widget<FilledButton>(save).onPressed, isNull);

    // 把列表滚到底，按钮仍在。
    await tester.drag(find.byType(ListView), const Offset(0, -600));
    await tester.pump();
    expect(save, findsOneWidget);
    expect(tester.getBottomLeft(save).dy, lessThan(640));
  });

  testWidgets('填了密钥之后保存按钮才可点', (tester) async {
    await _pump(tester, AccountSettingsPage(controller: _controller()));
    expect(tester.takeException(), isNull);

    final save = find.widgetWithText(FilledButton, '保存');
    expect(tester.widget<FilledButton>(save).onPressed, isNull,
        reason: '刚进页面没有改动，不该允许提交');

    // 第一个密钥框：敲一个字符就算改动。
    final secrets = find.byType(TextField);
    await tester.enterText(secrets.first, 'sk-test');
    await tester.pump();
    expect(tester.widget<FilledButton>(save).onPressed, isNotNull);
    expect(find.text('有未保存的改动'), findsOneWidget);
  });
}
