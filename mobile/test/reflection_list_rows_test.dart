import 'package:aiclaw_mobile/ui/ai_theme.dart';
import 'package:aiclaw_mobile/ui/reflection_list_rows.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

Widget _wrap(Widget child) => MaterialApp(home: Scaffold(body: child));

void main() {
  testWidgets('文件夹行：左侧图标与名称、右侧数字与箭头', (tester) async {
    await tester.pumpWidget(
      _wrap(
        ReflectionFolderRow(
          name: '读书笔记',
          noteCount: 12,
          onTap: () {},
        ),
      ),
    );

    expect(find.text('读书笔记'), findsOneWidget);
    expect(find.text('12'), findsOneWidget);
    // 线条风格图标：和人物 / 文档列表的图标一套，不用填充的实心文件夹。
    expect(find.byIcon(Icons.folder_outlined), findsOneWidget);
    expect(find.byIcon(Icons.chevron_right), findsOneWidget);
    // 没有子文件夹时不显示展开箭头
    expect(find.byIcon(Icons.keyboard_arrow_right), findsNothing);

    // 名称在左，数字在右
    final nameX = tester.getCenter(find.text('读书笔记')).dx;
    final countX = tester.getCenter(find.text('12')).dx;
    final chevronX = tester.getCenter(find.byIcon(Icons.chevron_right)).dx;
    expect(nameX, lessThan(countX));
    expect(countX, lessThan(chevronX));
  });

  testWidgets('有子文件夹时行首出现展开箭头，点数字区不误触展开', (tester) async {
    var toggled = 0;
    var opened = 0;
    await tester.pumpWidget(
      _wrap(
        ReflectionFolderRow(
          name: '主题',
          noteCount: 3,
          expandable: true,
          onToggleExpand: () => toggled += 1,
          onTap: () => opened += 1,
        ),
      ),
    );

    expect(find.byIcon(Icons.keyboard_arrow_right), findsOneWidget);
    await tester.tap(find.byIcon(Icons.keyboard_arrow_right));
    expect(toggled, 1);
    expect(opened, 0);

    await tester.tap(find.text('主题'));
    expect(opened, 1);
  });

  testWidgets('笔记行：标题一行，摘要一行且只占一行', (tester) async {
    final longText = '这是一段很长的摘要，' * 20;
    await tester.pumpWidget(
      _wrap(
        SizedBox(
          width: 320,
          child: ReflectionNoteRow(
            title: '一个非常长的标题用来测试是否会被截断成一行而不是换行显示',
            when: '今天 14:24',
            preview: longText,
            onTap: () {},
          ),
        ),
      ),
    );

    final title = tester.widget<Text>(find.textContaining('一个非常长的标题'));
    final preview = tester.widget<Text>(find.textContaining('这是一段很长的摘要'));
    expect(title.maxLines, 1);
    expect(title.overflow, TextOverflow.ellipsis);
    expect(preview.maxLines, 1);
    expect(preview.overflow, TextOverflow.ellipsis);
    expect(preview.style!.fontSize, lessThan(16));

    // 标题在上，摘要在下；时间在标题右边同一行。
    final titleY = tester.getCenter(find.textContaining('一个非常长的标题')).dy;
    final previewY = tester.getCenter(find.textContaining('这是一段很长的摘要')).dy;
    expect(titleY, lessThan(previewY));
    final whenX = tester.getCenter(find.text('今天 14:24')).dx;
    expect(whenX, greaterThan(tester.getCenter(find.textContaining('一个非常长的标题')).dx));
  });

  testWidgets('两种行都是卡片：白底、圆角 14，和人物 / 会话首页同形', (tester) async {
    // design/03「两种行」：同一件事（一条可点开的记录）在同一屏应当是
    // 同一种形状。之前心得是裸 InkWell 铺在页面底色上，两个首页切成
    // 两个 App，这里把卡片形状钉住。
    await tester.pumpWidget(
      _wrap(
        Column(
          children: [
            ReflectionFolderRow(name: '读书笔记', noteCount: 2, onTap: () {}),
            ReflectionNoteRow(
              title: '一段标题',
              when: '今天',
              preview: '一段摘要',
              onTap: () {},
            ),
          ],
        ),
      ),
    );

    for (final label in const ['读书笔记', '一段标题']) {
      final material = tester.widget<Material>(
        find.ancestor(of: find.text(label), matching: find.byType(Material)).first,
      );
      expect(material.color, Theme.of(tester.element(find.text(label))).colorScheme.surfaceContainerLow,
          reason: '「$label」应该是卡片底色，不是页面底色');
      final shape = material.borderRadius as BorderRadius?;
      expect(shape?.topLeft.x, AiRadius.card, reason: '「$label」的圆角应统一为 AiRadius.card');
    }
  });

  testWidgets('子文件夹靠左缩进，卡片宽度不变', (tester) async {
    tester.view.physicalSize = const Size(360, 640);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(
      _wrap(
        Column(
          children: [
            ReflectionFolderRow(name: '父', noteCount: 1, onTap: () {}),
            ReflectionFolderRow(name: '子', noteCount: 1, depth: 1, onTap: () {}),
          ],
        ),
      ),
    );

    final parent = tester.getRect(find.ancestor(
      of: find.text('父'),
      matching: find.byType(Material),
    ).first);
    final child = tester.getRect(find.ancestor(
      of: find.text('子'),
      matching: find.byType(Material),
    ).first);
    // 宽度一致，只是内容整体右移一层。
    expect(child.width, parent.width);
    expect(tester.getTopLeft(find.text('子')).dx,
        greaterThan(tester.getTopLeft(find.text('父')).dx));
  });
}
