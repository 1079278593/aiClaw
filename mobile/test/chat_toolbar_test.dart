import 'package:aiclaw_mobile/src/app_controller.dart';
import 'package:aiclaw_mobile/src/chat_models.dart';
import 'package:aiclaw_mobile/ui/ai_theme.dart';
import 'package:aiclaw_mobile/ui/chat_page.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 聊天页、人物-对话、心得对话的输入框上方必须是同一行工具条。
///
/// 之前三处各写一套：聊天页把五个入口收进顶栏「⋯」菜单，人物-对话放在
/// 「整理」那一行，心得对话顶栏又摆了三个。这里把「同一行、同一组图标、
/// 不重复出现」这三点钉住。
AppController _controller() {
  final controller = AppController()
    ..config = ServerConfig.fromJson(const {
      'availableProviders': ['deepseek'],
      'defaultProvider': 'deepseek',
      'defaultModel': 'ds-v4-flash',
      'providers': {
        'deepseek': {
          'models': [
            {'id': 'ds-v4-flash', 'label': 'V4 Flash'},
          ],
        },
      },
    })
    ..baseUrl = 'http://x';
  controller.machine.selectSession('s1');
  return controller;
}

Future<void> _pump(WidgetTester tester, AppController controller, Widget page) async {
  tester.view.physicalSize = const Size(400, 860);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  await tester.pumpWidget(MaterialApp(theme: aiTheme(controller), home: page));
  await tester.pump();
}

/// 工具条那五个入口。
const _toolIcons = [
  Icons.tune,
  Icons.bookmarks_outlined,
  Icons.photo_library_outlined,
  Icons.compress,
  Icons.attach_file_outlined,
];

void _expectToolbar(WidgetTester tester, {required bool organize}) {
  for (final icon in _toolIcons) {
    expect(find.byIcon(icon), findsOneWidget, reason: '$icon 应该正好出现一次');
  }
  expect(find.text('整理'), organize ? findsOneWidget : findsNothing);

  // 五个图标在同一行、按「模型 → 领域 → 附图 → 压缩 → 附带」从左往右。
  final boxes = [for (final icon in _toolIcons) tester.getRect(find.byIcon(icon))];
  for (var i = 1; i < boxes.length; i += 1) {
    expect((boxes[i].center.dy - boxes[0].center.dy).abs(), lessThan(2),
        reason: '五个入口应在同一行');
    expect(boxes[i].left, greaterThan(boxes[i - 1].right), reason: '顺序与人物-对话页一致');
  }

  // 它们贴在右侧：最后一个图标的右边缘应接近页面右边（留 12 内边距）。
  expect(boxes.last.right, greaterThan(tester.view.physicalSize.width - 40));
}

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  testWidgets('普通聊天页：五个入口在输入框上方一行，顶栏不再有「⋯」菜单', (tester) async {
    final controller = _controller();
    await _pump(tester, controller, ChatPage(controller: controller, sessionId: 's1'));

    _expectToolbar(tester, organize: false);
    expect(find.byType(PopupMenuButton<String>), findsNothing,
        reason: '顶栏的「⋯」已经把图片 / 压缩 / 附带文档收走过一次，不该再有');
  });

  testWidgets('嵌在人物页时，同一排按钮只出现一次（不额外占用顶栏）', (tester) async {
    final controller = _controller();
    await _pump(
      tester,
      controller,
      ChatPage(controller: controller, sessionId: 's1', embedded: true),
    );

    _expectToolbar(tester, organize: false);
    expect(find.byType(PopupMenuButton<String>), findsNothing);
  });

  testWidgets('320 窄屏排得下，不溢出', (tester) async {
    final controller = _controller();
    await _pump(tester, controller, ChatPage(controller: controller, sessionId: 's1'));
    tester.view.physicalSize = const Size(320, 640);
    await tester.pump();
    await tester.pump();

    _expectToolbar(tester, organize: false);
    expect(tester.takeException(), isNull);
  });
}
