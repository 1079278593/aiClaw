import 'package:aiclaw_mobile/src/app_controller.dart';
import 'package:aiclaw_mobile/src/chat_models.dart';
import 'package:aiclaw_mobile/ui/chat_page.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

/// 「正在生成」占位的最短停留。
///
/// 曾经的表现：占位只在「气泡一个字都没有」的那一小段存在。模型第一个 token
/// 常常一两百毫秒就到了，占位闪一下就消失——看起来像界面抖了一下，
/// 而不是「它在思考」。
///
/// 现在占位有 600ms 下限，并且**会压住已经到达的内容**，期满才一次性铺开。
AppController _controller({String? firstText}) {
  final controller = AppController();
  controller.machine.selectSession('s1');
  final runtime = controller.machine.runtimeOf('s1');
  runtime.messages.add(DisplayMessage(id: 'u1', role: 'user', text: '写一段话'));
  runtime.messages.add(
    DisplayMessage(id: 'a1', role: 'assistant', text: firstText ?? ''),
  );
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
  testWidgets('第一个 chunk 到了，占位仍要停留满下限', (tester) async {
    final controller = _controller();
    await _pump(tester, controller);

    // 按发送：占位立刻出现（这是 beginTurn 的职责）。
    controller.machine.beginTurn('s1');
    await tester.pump();
    expect(find.text('正在生成'), findsOneWidget);

    // 模型很快回了第一段：正文已经进了 state，但还不该显示。
    controller.machine.runtimeOf('s1').messages.last.text = '第一个字';
    controller.machine.notifyForTest();
    await tester.pump(const Duration(milliseconds: 100));

    expect(find.text('正在生成'), findsOneWidget,
        reason: '不足 600ms 时占位不能消失，否则就是一闪');
    expect(find.text('第一个字'), findsNothing,
        reason: '正文要等占位期满再铺开，否则等于把占位挤掉');

    // 期满：占位让位给正文。
    await tester.pump(const Duration(milliseconds: 600));
    expect(find.text('第一个字'), findsOneWidget);
    expect(find.text('正在生成'), findsNothing);
  });

  testWidgets('一直没内容时占位不会自己消失', (tester) async {
    final controller = _controller();
    await _pump(tester, controller);

    controller.machine.beginTurn('s1');
    await tester.pump();
    expect(find.text('正在生成'), findsOneWidget);

    // 超过下限但仍在等待：占位继续在。
    await tester.pump(const Duration(seconds: 2));
    expect(find.text('正在生成'), findsOneWidget,
        reason: '下限只是最短时间，不是到时就走');
  });
}
