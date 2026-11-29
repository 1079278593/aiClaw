import 'package:aiclaw_mobile/src/api_client.dart';
import 'package:aiclaw_mobile/src/app_controller.dart';
import 'package:aiclaw_mobile/ui/ai_theme.dart';
import 'package:aiclaw_mobile/ui/reflection_list_rows.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

class _Empty extends ApiClient {}

Future<void> _pump(WidgetTester tester, Widget child) async {
  tester.view.physicalSize = const Size(400, 900);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  await tester.pumpWidget(MaterialApp(
    theme: aiTheme(AppController(api: _Empty())),
    home: Scaffold(body: child),
  ));
  await tester.pump();
}

void main() {
  testWidgets('文件夹行的图标起点和别的卡片一样，不在左边多留一个箭头位', (tester) async {
    await _pump(
      tester,
      Column(
        children: [
          ReflectionFolderRow(name: '读书', noteCount: 3, onTap: () {}),
          ReflectionFolderRow(name: '主题', noteCount: 3, expandable: true, onTap: () {}),
        ],
      ),
    );

    final card = tester.getRect(find.ancestor(
      of: find.text('读书'),
      matching: find.byType(Material),
    ).first);
    final icon = tester.getRect(find.descendant(
      of: find.byType(ReflectionFolderRow).at(0),
      matching: find.byIcon(Icons.folder_outlined),
    ));

    // 卡片左 12 内边距 = 图标左边缘。多出一个展开槽就会是 36 左右。
    expect(icon.left - card.left, closeTo(AiCardRow.padding.left, 0.5),
        reason: '文件夹图标应该紧贴卡片内边距，不该再让出一个展开位');

    // 可展开的那一行图标位置也一样：箭头挪到右侧，不再挤压左边。
    final rects = [
      tester.getRect(find.descendant(of: find.byType(ReflectionFolderRow).at(0), matching: find.byIcon(Icons.folder_outlined))),
      tester.getRect(find.descendant(of: find.byType(ReflectionFolderRow).at(1), matching: find.byIcon(Icons.folder_outlined))),
    ];
    expect(rects[0].left, closeTo(rects[1].left, 0.5),
        reason: '有没有子文件夹时，图标起点必须一致');
  });

  testWidgets('文件夹图标是线条风格，不是整块实心色', (tester) async {
    await _pump(tester, ReflectionFolderRow(name: '读书', noteCount: 1, onTap: () {}));
    // 用 outlined 图标：填充的那个是整块色，和周围线条图标不是一套。
    expect(find.byIcon(Icons.folder_outlined), findsOneWidget);
    expect(find.byIcon(Icons.folder), findsNothing);
  });

  testWidgets('心得的文件夹卡片和会话卡片同高', (tester) async {
    await _pump(
      tester,
      Column(
        children: [
          ReflectionFolderRow(name: '读书', noteCount: 1, onTap: () {}),
          ReflectionNoteRow(title: '标题', preview: '摘要', when: '今天', onTap: () {}),
        ],
      ),
    );
    final folder = tester.getRect(find.ancestor(of: find.text('读书'), matching: find.byType(Material)).first);
    final note = tester.getRect(find.ancestor(of: find.text('标题'), matching: find.byType(Material)).first);
    expect(folder.height, closeTo(AiCardRow.minHeight, 1));
    expect(note.height, greaterThanOrEqualTo(AiCardRow.minHeight));
  });
}
