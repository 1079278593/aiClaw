import 'package:aiclaw_mobile/src/app_controller.dart';
import 'package:aiclaw_mobile/src/chat_models.dart';
import 'package:aiclaw_mobile/ui/chat_page.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

/// 一条用户消息 + 一条 AI 消息。AI 那条走 `MarkdownBody(selectable: true)`，
/// 正是会抢走父级 tap 的那一类。
AppController _seededController() {
  final controller = AppController();
  controller.machine.selectSession('s1');
  final runtime = controller.machine.runtimeOf('s1');
  runtime.messages.addAll([
    DisplayMessage(id: 'u1', role: 'user', text: '我上周跟他说了搬家的事'),
    DisplayMessage(id: 'a1', role: 'assistant', text: '他当时什么反应？'),
  ]);
  return controller;
}

Future<void> _pump(WidgetTester tester, AppController controller) async {
  tester.view.physicalSize = const Size(400, 900);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  await tester.pumpWidget(MaterialApp(
    home: ChatPage(controller: controller, sessionId: 's1'),
  ));
  await tester.pump();
}

/// 输入框拿没拿到焦点。焦点在 = 键盘会弹起来。
///
/// 用 `TextField` 自己的 controller 判断，不要用 `EditableText`：
/// 消息气泡里的可选中文本也会渲染 `EditableText`，`find...first` 在列表
/// 滚动后可能指向别处，读出来永远是 false。
bool _inputFocused(WidgetTester tester) {
  final field = tester.widget<TextField>(find.byType(TextField).first);
  final state = tester.state<EditableTextState>(find.descendant(
    of: find.byWidget(field),
    matching: find.byType(EditableText),
  ));
  return state.widget.focusNode.hasFocus;
}

/// 直接给输入框要焦点。比点一下更稳定：测试环境没有真键盘，
/// 而且 `TextField` 外面还包着补全、图片这些会抢手势的层。
Future<void> _focusInput(WidgetTester tester) async {
  await tester.tap(find.byType(TextField).first);
  await tester.pump();
  // 点不到时（比如被别的层挡住）直接请求焦点，保证前置条件成立。
  if (!_inputFocused(tester)) {
    tester.state<EditableTextState>(find.descendant(
      of: find.byType(TextField).first,
      matching: find.byType(EditableText),
    )).widget.focusNode.requestFocus();
    await tester.pump();
  }
}

void main() {
  testWidgets('点自己的气泡能收起键盘', (tester) async {
    final controller = _seededController();
    await _pump(tester, controller);

    await _focusInput(tester);
    expect(_inputFocused(tester), isTrue);

    // 用户气泡是纯 Text，过去它不在任何能收键盘的手势里。
    await tester.tap(find.text('我上周跟他说了搬家的事'));
    await tester.pump();
    expect(_inputFocused(tester), isFalse, reason: '点自己的话应当收起键盘');
  });

  testWidgets('点 AI 气泡也能收起键盘', (tester) async {
    final controller = _seededController();
    await _pump(tester, controller);

    await _focusInput(tester);
    expect(_inputFocused(tester), isTrue);

    await tester.tap(find.text('他当时什么反应？'));
    await tester.pump();
    expect(_inputFocused(tester), isFalse, reason: '点 AI 回复应当收起键盘');
  });

  testWidgets('点消息区空白处能收起键盘', (tester) async {
    final controller = _seededController();
    await _pump(tester, controller);

    await _focusInput(tester);
    expect(_inputFocused(tester), isTrue);

    // 两条气泡都很高，顶部这块基本是空白。
    await tester.tapAt(const Offset(200, 140));
    await tester.pump();
    expect(_inputFocused(tester), isFalse, reason: '点空白也应收起键盘');
  });

  testWidgets('拖动滚动消息时不收起键盘', (tester) async {
    final controller = _seededController();
    // 多塞几条，让列表真的能滚。
    final runtime = controller.machine.runtimeOf('s1');
    for (var index = 0; index < 30; index += 1) {
      runtime.messages.add(
        DisplayMessage(id: 'a-extra-$index', role: 'assistant', text: '第 $index 条补充说明'),
      );
    }
    await _pump(tester, controller);

    await _focusInput(tester);
    expect(_inputFocused(tester), isTrue);

    // 手指从消息区往上划一段明显的距离：这是「看历史」，不是「点一下」。
    await tester.drag(find.byType(ListView).first, const Offset(0, -220));
    await tester.pump();
    expect(_inputFocused(tester), isTrue, reason: '滚动看对话不该顺手收键盘');
  });

  testWidgets('打开会话直接停在最新一条，不用手动往下滑', (tester) async {
    final controller = _seededController();
    final runtime = controller.machine.runtimeOf('s1');
    // 塞够多，让列表高度明显超出一屏：这样「停在第一条」和「停在最新一条」
    // 的滚动位置差异才可观察。
    for (var index = 0; index < 40; index += 1) {
      runtime.messages.add(
        DisplayMessage(id: 'm-$index', role: 'assistant', text: '第 $index 条消息内容'),
      );
    }
    await _pump(tester, controller);
    // 首帧只量出屏幕内的高度，贴底要跨几帧才稳定，多泵几帧。
    for (var i = 0; i < 10; i += 1) {
      await tester.pump(const Duration(milliseconds: 16));
    }

    // 直接读 ListView 自己的 controller，避免匹配到订阅了多个 Scrollable 的歧义。
    final listView = tester.widget<ListView>(find.byType(ListView).first);
    final position = listView.controller!.position;
    expect(position.maxScrollExtent, greaterThan(0), reason: '前置条件：列表要能滚动');
    // 允许几像素误差：文本行高与 padding 的取整。
    expect(
      position.pixels,
      closeTo(position.maxScrollExtent, 2),
      reason: '进入会话应当直接滚到底部看最新消息',
    );
  });
}
