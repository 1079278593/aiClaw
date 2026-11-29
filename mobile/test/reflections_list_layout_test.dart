import 'package:aiclaw_mobile/src/api_client.dart';
import 'package:aiclaw_mobile/src/app_controller.dart';
import 'package:aiclaw_mobile/ui/ai_theme.dart';
import 'package:aiclaw_mobile/ui/reflections_list_page.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 只回答「心得树」的接口：两个文件夹 + 一个带子文件夹的文件夹。
class _Api extends ApiClient {
  @override
  Future<Map<String, Object?>> getJson(Uri uri, {String token = ''}) async {
    if (uri.path.endsWith('/api/reflections')) {
      return {
        'tree': [
          {
            'name': '读书笔记',
            'path': 'reflections/读书笔记',
            'kind': 'directory',
            'noteCount': 12,
            'children': <Object?>[],
          },
          {
            'name': '工作',
            'path': 'reflections/工作',
            'kind': 'directory',
            'noteCount': 3,
            'children': [
              {
                'name': '复盘',
                'path': 'reflections/工作/复盘',
                'kind': 'directory',
                'noteCount': 3,
                'children': <Object?>[],
              },
            ],
          },
        ],
      };
    }
    return const {};
  }
}

Future<void> _pump(WidgetTester tester, AppController controller, Size size) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  await tester.pumpWidget(MaterialApp(
    theme: aiTheme(controller),
    home: ReflectionsListPage(controller: controller),
  ));
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 200));
}

AppController _controller() => AppController(api: _Api())
  ..baseUrl = 'http://x'
  ..token = 't';

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  testWidgets('心得首页的文件夹是卡片：左右 16、卡片间距 8', (tester) async {
    await _pump(tester, _controller(), const Size(400, 900));

    final first = tester.getRect(find.ancestor(
      of: find.text('读书笔记'),
      matching: find.byType(Material),
    ).first);
    final second = tester.getRect(find.ancestor(
      of: find.text('工作'),
      matching: find.byType(Material),
    ).first);

    // 和「聊天」「人物」两页同一套边距（design/03 卡片行）。
    expect(first.left, 16);
    expect(first.right, 400 - 16);
    expect(second.top - first.bottom, 8);
  });

  testWidgets('展开子文件夹后，子卡片靠左缩进、宽度不变', (tester) async {
    await _pump(tester, _controller(), const Size(400, 900));

    await tester.tap(find.byIcon(Icons.keyboard_arrow_right));
    await tester.pump();

    final parent = tester.getRect(find.ancestor(
      of: find.text('工作'),
      matching: find.byType(Material),
    ).first);
    final child = tester.getRect(find.ancestor(
      of: find.text('复盘'),
      matching: find.byType(Material),
    ).first);
    expect(child.width, parent.width);
    expect(child.top - parent.bottom, 8);
    // 子卡的内容整体右移一层，而不是整张卡缩窄。
    expect(
      tester.getTopLeft(find.text('复盘')).dx,
      greaterThan(tester.getTopLeft(find.text('工作')).dx),
    );
  });

  testWidgets('320 窄屏不溢出', (tester) async {
    await _pump(tester, _controller(), const Size(320, 640));
    expect(tester.takeException(), isNull);
    expect(find.text('读书笔记'), findsOneWidget);
  });
}
