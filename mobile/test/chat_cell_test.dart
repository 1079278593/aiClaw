import 'package:aiclaw_mobile/src/app_controller.dart';
import 'package:aiclaw_mobile/src/chat_models.dart';
import 'package:aiclaw_mobile/ui/chat_cell.dart';
import 'package:aiclaw_mobile/ui/chat_page.dart';
import 'package:aiclaw_mobile/ui/reflection_page.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

/// 一条 assistant 消息 + 一次 `propose_change` 的工具结果。
DisplayMessage _withProposal(String id) {
  return DisplayMessage(
    id: 'a1',
    role: 'assistant',
    text: '已经按你说的改好了。',
    tools: [
      ToolBlock(
        callId: 'c1',
        name: 'propose_change',
        arguments: '{"target":"reflections/认知/某篇.md"}',
        result: '已创建提案 $id（update reflections/认知/某篇.md），等待用户在「待应用」中确认。',
      ),
    ],
  );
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
  group('提案解析', () {
    test('从 propose_change 的返回里取出 id、类型和目标', () {
      final refs = proposalsInMessage(_withProposal('20261206T023512-ab3'));
      expect(refs, hasLength(1));
      expect(refs.first.id, '20261206T023512-ab3');
      expect(refs.first.changeType, 'update');
      expect(refs.first.target, 'reflections/认知/某篇.md');
      expect(refs.first.label, '修改');
    });

    test('没有提案的消息不产出按钮', () {
      final refs = proposalsInMessage(DisplayMessage(id: 'a2', role: 'assistant', text: '你好'));
      expect(refs, isEmpty);
    });

    test('新建的提案写「新建」', () {
      final refs = proposalsInMessage(DisplayMessage(
        id: 'a3',
        role: 'assistant',
        tools: [
          ToolBlock(
            callId: 'c1',
            name: 'propose_change',
            arguments: '',
            result: '已创建提案 20261206T023512-zzz（create reflections/读书/新篇.md），等待用户在「待应用」中确认。',
          ),
        ],
      ));
      expect(refs.first.label, '新建');
    });
  });

  testWidgets('回答里带提案时，气泡内先给「查看改动」而不是直接应用', (tester) async {
    final controller = AppController();
    controller.machine.selectSession('s1');
    controller
        .machine
        .runtimeOf('s1')
        .messages
        .add(_withProposal('20261206T023512-ab3'));
    await _pump(tester, controller);

    // 入口是「看」，不是「改」：应用不可撤销，点之前得先读一遍。
    expect(find.text('查看改动'), findsOneWidget);
    expect(find.text('应用'), findsNothing);
    // 按钮下面说明它属于哪一条提案，点得进去看原文。
    expect(find.text('修改 · 某篇'), findsOneWidget);

    // 点开是 base / proposed 两份对比，确认按钮在那张页上。
    await tester.tap(find.text('查看改动'));
    await tester.pump();
    expect(find.text('查看改动'), findsOneWidget);
  });

  testWidgets('文章名只写文件名，不把整条路径塞进气泡', (tester) async {
    final controller = AppController();
    controller.machine.selectSession('s1');
    controller
        .machine
        .runtimeOf('s1')
        .messages
        .add(_withProposal('20261206T023512-ab3'));
    await _pump(tester, controller);

    // 气泡 0.86 屏宽，整条 `reflections/认知/某篇.md` 会被省略号吃掉一半。
    // 只断言 chip 里的文字：工具参数那块本来就带完整路径，不该算进来。
    expect(
      find.descendant(
        of: find.byType(InkWell),
        matching: find.textContaining('reflections/'),
      ),
      findsNothing,
    );
    expect(find.text('修改 · 某篇'), findsOneWidget);
  });

  testWidgets('文章名可点，直接打开原文', (tester) async {
    final controller = AppController();
    controller.machine.selectSession('s1');
    controller
        .machine
        .runtimeOf('s1')
        .messages
        .add(_withProposal('20261206T023512-ab3'));
    await _pump(tester, controller);

    await tester.tap(find.text('修改 · 某篇'));
    await tester.pumpAndSettle();

    // 打开的是心得详情页，不是对比弹层。
    expect(find.byType(ReflectionPage), findsOneWidget);
  });

  testWidgets('等待生成时气泡在左、且只有一条助手气泡', (tester) async {
    final controller = AppController();
    controller.machine.selectSession('s1');
    final runtime = controller.machine.runtimeOf('s1');
    runtime.messages.add(DisplayMessage(id: 'u1', role: 'user', text: '帮我改一下那篇'));
    // 发送时客户端自己先占位（不等服务端 chatStart）。
    controller.machine.beginTurn('s1');
    expect(runtime.messages.where((m) => m.role == 'assistant'), hasLength(1));

    await _pump(tester, controller);
    expect(find.text('正在生成'), findsOneWidget);

    // 服务端 chatStart 到了：认领这条占位，不新插一条。
    runtime.isStreaming = true;
    runtime.awaitingReply = false;
    runtime.currentRunId = 'run-9';
    runtime.lastSequence = 0;
    runtime.messages.last.runId = 'run-9';
    await tester.pump();
    expect(runtime.messages.where((m) => m.role == 'assistant'), hasLength(1));
    expect(find.text('正在生成'), findsOneWidget);
  });

  testWidgets('没有提案的回答里不放按钮', (tester) async {
    final controller = AppController();
    controller.machine.selectSession('s1');
    controller
        .machine
        .runtimeOf('s1')
        .messages
        .add(DisplayMessage(id: 'a1', role: 'assistant', text: '他当时什么反应？'));
    await _pump(tester, controller);

    expect(find.text('查看改动'), findsNothing);
  });

  testWidgets('生成中还没吐出正文时，气泡里有「正在生成」', (tester) async {
    final controller = AppController();
    controller.machine.selectSession('s1');
    final runtime = controller.machine.runtimeOf('s1');
    runtime.messages.add(DisplayMessage(id: 'u1', role: 'user', text: '帮我改一下那篇'));
    // 服务端已经 chatStart，但第一个 chunk 还没到：这正是那几秒「什么都没有」。
    runtime.messages.add(DisplayMessage(id: 'run-1', role: 'assistant', runId: 'run-1'));
    runtime.isStreaming = true;
    await _pump(tester, controller);

    expect(find.text('正在生成'), findsOneWidget);
  });

  testWidgets('生成结束后空气泡整条不画，不留下空壳', (tester) async {
    final controller = AppController();
    controller.machine.selectSession('s1');
    final runtime = controller.machine.runtimeOf('s1');
    runtime.messages.add(DisplayMessage(id: 'run-1', role: 'assistant', runId: 'run-1'));
    runtime.isStreaming = false;
    await _pump(tester, controller);

    expect(find.text('正在生成'), findsNothing);
    // 整条不画：消息区里不该留下被撑出来的空壳气泡。
    expect(
      find.byWidgetPredicate((widget) => widget is Container && widget.decoration != null),
      findsNothing,
    );
  });

  testWidgets('只有推理、正文还没开始时，占位仍在', (tester) async {
    final controller = AppController();
    controller.machine.selectSession('s1');
    final runtime = controller.machine.runtimeOf('s1');
    runtime.messages.add(DisplayMessage(id: 'u1', role: 'user', text: '帮我改一下那篇'));
    runtime.messages.add(
      DisplayMessage(id: 'run-1', role: 'assistant', runId: 'run-1', reasoning: '先看看原文'),
    );
    runtime.isStreaming = true;
    await _pump(tester, controller);

    // 推理已经在流，但正文还是空的：这仍是「等待第一段正文」。
    // 以前把「有推理」算成已经开写，占位会闪一下就消失，然后静等好几秒。
    expect(find.text('正在生成'), findsOneWidget);
  });
}
