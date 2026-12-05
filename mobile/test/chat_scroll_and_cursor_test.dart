import 'package:aiclaw_mobile/src/app_controller.dart';
import 'package:aiclaw_mobile/src/chat_models.dart';
import 'package:aiclaw_mobile/ui/chat_page.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

/// 两条实测里踩到的问题，各自钉住一个不变量：
///
/// 1. 输入框在「键盘起来之后」必须还能拖动光标、选择文字。曾经为了给长按
///    说话让路把 `enableInteractiveSelection` 关掉了，而它不会随打字自动
///    恢复，打完字光标就拖不动。
/// 2. 生成中用户上滑之后，不能有任何一帧把位置拉回底部。曾经「离底部小于
///    阈值就贴底」在流式每几十毫秒就重新判定一次，用户刚滑开就被拽回去，
///    表现成「界面拖不动」。
AppController _controller({int extra = 0}) {
  final controller = AppController();
  controller.machine.selectSession('s1');
  final runtime = controller.machine.runtimeOf('s1');
  runtime.messages.addAll([
    DisplayMessage(id: 'u1', role: 'user', text: '第一句'),
    DisplayMessage(id: 'a1', role: 'assistant', text: '第二句'),
  ]);
  for (var index = 0; index < extra; index += 1) {
    runtime.messages.add(
      DisplayMessage(id: 'extra-$index', role: 'assistant', text: '第 $index 条内容'),
    );
  }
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
  for (var i = 0; i < 12; i += 1) {
    await tester.pump(const Duration(milliseconds: 16));
  }
}

TextField _field(WidgetTester tester) =>
    tester.widget<TextField>(find.byType(TextField).first);

ScrollPosition _listPosition(WidgetTester tester) {
  final listView = tester.widget<ListView>(find.byType(ListView).first);
  return listView.controller!.position;
}

void main() {
  testWidgets('输入框有字时允许拖动光标和选择文字', (tester) async {
    await _pump(tester, _controller());

    // 空输入框关掉选择：没有可选的文字，开着只会让长按弹出放大镜压住录音浮层。
    // 关键是它必须**随文字出现而恢复**，而不是在首次构建时算一次就定死。
    expect(_field(tester).enableInteractiveSelection, isFalse);

    await tester.enterText(find.byType(TextField), '把中间这几个字改掉');
    await tester.pump();
    expect(
      _field(tester).enableInteractiveSelection,
      isTrue,
      reason: '有字之后必须能拖动光标、改中间的字',
    );

    // 清空后回到「只做长按说话」的状态。
    await tester.enterText(find.byType(TextField), '');
    await tester.pump();
    expect(_field(tester).enableInteractiveSelection, isFalse);
  });

  testWidgets('生成中用户上滑后，新的输出不会把位置拉回底部', (tester) async {
    final controller = _controller(extra: 40);
    await _pump(tester, controller);

    final position = _listPosition(tester);
    expect(position.maxScrollExtent, greaterThan(0), reason: '前置条件：列表要能滚');
    expect(
      position.pixels,
      closeTo(position.maxScrollExtent, 2),
      reason: '刚进来应当贴底',
    );

    // 模拟开始生成：一个 assistant 气泡，会持续变长。
    final runtime = controller.machine.runtimeOf('s1');
    runtime.isStreaming = true;
    final streaming = DisplayMessage(id: 'run-x', role: 'assistant', text: '');
    runtime.messages.add(streaming);
    controller.notifyListeners();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 16));

    // 用户上滑去看回答的第一行。
    await tester.drag(find.byType(ListView).first, const Offset(0, 260));
    // 断线时顶部有一条 indeterminate 进度条，永远「settle」不了，只能定帧等。
    for (var i = 0; i < 20; i += 1) {
      await tester.pump(const Duration(milliseconds: 16));
    }
    final afterDrag = position.pixels;
    expect(
      afterDrag,
      lessThan(position.maxScrollExtent - 40),
      reason: '前置条件：上滑之后确实离底部有一段距离',
    );

    // 内容继续往外吐：以前每一帧都会 jumpTo 到底，这里必须一动不动。
    for (var i = 0; i < 12; i += 1) {
      streaming.text += '又一段新的输出，让气泡继续长高。';
      controller.notifyListeners();
      await tester.pump(const Duration(milliseconds: 16));
    }

    expect(
      position.pixels,
      closeTo(afterDrag, 1),
      reason: '用户在读上面时，新输出不该把视口拽回底部',
    );
  });

  testWidgets('用户滑回底部后恢复跟随', (tester) async {
    final controller = _controller(extra: 40);
    await _pump(tester, controller);
    final position = _listPosition(tester);

    final runtime = controller.machine.runtimeOf('s1');
    runtime.isStreaming = true;
    final streaming = DisplayMessage(id: 'run-y', role: 'assistant', text: '');
    runtime.messages.add(streaming);
    controller.notifyListeners();
    await tester.pump();

    await tester.drag(find.byType(ListView).first, const Offset(0, 200));
    for (var i = 0; i < 20; i += 1) {
      await tester.pump(const Duration(milliseconds: 16));
    }
    expect(position.maxScrollExtent - position.pixels, greaterThan(40));

    // 自己滑回底部。
    position.jumpTo(position.maxScrollExtent);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 16));

    // 再吐新内容：这次应该跟着走。
    streaming.text += '继续输出。';
    controller.notifyListeners();
    for (var i = 0; i < 3; i += 1) {
      streaming.text += '继续输出。';
      controller.notifyListeners();
      await tester.pump(const Duration(milliseconds: 16));
    }
    expect(
      position.pixels,
      closeTo(position.maxScrollExtent, 2),
      reason: '滑回底部就该重新贴底',
    );
  });
}
