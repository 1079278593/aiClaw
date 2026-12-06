import 'package:aiclaw_mobile/src/app_controller.dart';
import 'package:aiclaw_mobile/src/chat_models.dart';
import 'package:aiclaw_mobile/ui/chat_page.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

/// 「重新生成」在界面上的落点。
///
/// 这条按钮会**删掉**当前回答再重跑，所以只挂在最后一条回答上：对中间那些
/// 点一下，后面几轮对话会被一起裁掉，用户根本没打算丢那几轮。
AppController _controller({bool streaming = false}) {
  final controller = AppController();
  controller.machine.selectSession('s1');
  final runtime = controller.machine.runtimeOf('s1');
  runtime.messages.add(DisplayMessage(id: 'u1', role: 'user', text: '第一问'));
  runtime.messages.add(DisplayMessage(id: 'a1', role: 'assistant', text: '第一答'));
  runtime.messages.add(DisplayMessage(id: 'u2', role: 'user', text: '第二问'));
  runtime.messages.add(DisplayMessage(id: 'a2', role: 'assistant', text: '第二答'));
  if (streaming) runtime.isStreaming = true;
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

void main() {
  testWidgets('只有最后一条回答挂「重新生成」，中间那条不挂', (tester) async {
    final controller = _controller();
    await _pump(tester, controller);

    expect(find.text('第一答'), findsOneWidget);
    expect(find.text('第二答'), findsOneWidget);
    // 全页只有一颗：挂在最后一条回答下面。
    expect(find.text('重新生成'), findsOneWidget);

    final button = tester.getTopLeft(find.text('重新生成'));
    final lastAnswer = tester.getTopLeft(find.text('第二答'));
    expect(button.dy, greaterThan(lastAnswer.dy),
        reason: '按钮要在最后一条回答之下，不在页面别处');
  });

  testWidgets('正在生成时不给重新生成（避免和这一轮抢同一个会话）', (tester) async {
    final controller = _controller(streaming: true);
    await _pump(tester, controller);
    expect(find.text('重新生成'), findsNothing);
  });

  testWidgets('点一下就当场把那轮回答换成「正在生成」', (tester) async {
    final controller = _controller();
    await _pump(tester, controller);

    // 测试环境连不上服务端，`AppController.regenerateChat` 会被 `socket.isOpen`
    // 拦住。这里直接走状态机（界面那一层走的是同一条路径），验证「按下去当场
    // 就把旧回答换成占位」这个可见结果。
    controller.machine.regenerate('s1', 'a2', {'type': 'regenerateMessage'});
    await tester.pump();

    // 旧回答消失、占位接手：用户按完立刻看到变化，不会以为没生效。
    expect(find.text('第二答'), findsNothing);
    expect(find.text('第一答'), findsOneWidget, reason: '只动最后一条回答');
    expect(find.text('第二问'), findsOneWidget, reason: '提问要留着，服务端拿它再问一次');
    expect(find.text('正在生成'), findsOneWidget);
  });
}
