import 'package:aiclaw_mobile/src/app_controller.dart';
import 'package:aiclaw_mobile/src/chat_models.dart';
import 'package:aiclaw_mobile/src/frontmatter.dart';
import 'package:aiclaw_mobile/ui/chat_page.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('开头版本头被剥掉，正文不动', () {
    const raw = '---\nschemaVersion: 1\n---\n\n第一段。\n\n第二段。';
    expect(stripFrontmatter(raw), '第一段。\n\n第二段。');
    expect(stripVersionHeaderNoise(raw), '第一段。\n\n第二段。');
  });

  test('正文中间的 --- 分割线不会被误删', () {
    const raw = '---\nschemaVersion: 1\n---\n\n上半\n\n---\n\n下半';
    final cleaned = stripVersionHeaderNoise(raw);
    expect(cleaned, contains('---\n\n下半'));
    expect(cleaned, isNot(contains('schemaVersion')));
  });

  test('混进正文中段的那一份版本头也会被清掉', () {
    // 模型照着抄回来、已经写进文件的旧数据：版本头在第二段的位置。
    const raw = '---\nschemaVersion: 1\n---\n\n第一段。\n\n---\nschemaVersion: 1\n---\n\n第二段。';
    final cleaned = stripVersionHeaderNoise(raw);
    expect(cleaned, '第一段。\n\n第二段。');
  });

  test('没有版本头时原样返回', () {
    expect(stripVersionHeaderNoise('就是一段话'), '就是一段话');
    expect(stripVersionHeaderNoise(''), '');
  });

  testWidgets('没有可见内容的消息不画气泡', (tester) async {
    final controller = AppController();
    controller.machine.selectSession('s1');
    final runtime = controller.machine.runtimeOf('s1');
    // 真实历史里出现过这类消息：生成中被取消，只剩一个空壳。
    runtime.messages.add(DisplayMessage(id: 'a1', role: 'assistant'));
    controller.showProcess = false;

    await tester.pumpWidget(MaterialApp(home: ChatPage(controller: controller, sessionId: 's1')));
    await tester.pump();

    final bubbles = find.byWidgetPredicate((widget) =>
        widget is Container &&
        widget.decoration is BoxDecoration &&
        (widget.decoration as BoxDecoration).borderRadius != null);
    expect(bubbles, findsNothing, reason: '空消息不该被撑成一个气泡');
  });

  testWidgets('有正文的消息照旧画气泡', (tester) async {
    final controller = AppController();
    controller.machine.selectSession('s1');
    controller.machine.runtimeOf('s1').messages.add(DisplayMessage(
          id: 'a1',
          role: 'assistant',
          text: '你好',
        ));

    await tester.pumpWidget(MaterialApp(home: ChatPage(controller: controller, sessionId: 's1')));
    await tester.pump();

    final bubbles = find.byWidgetPredicate((widget) =>
        widget is Container &&
        widget.decoration is BoxDecoration &&
        (widget.decoration as BoxDecoration).borderRadius != null);
    expect(bubbles, findsOneWidget);
  });
}
