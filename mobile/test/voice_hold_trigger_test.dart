import 'package:aiclaw_mobile/src/app_controller.dart';
import 'package:aiclaw_mobile/src/chat_models.dart';
import 'package:aiclaw_mobile/ui/chat_page.dart';
import 'package:aiclaw_mobile/ui/voice_input.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

/// 长按空输入框必须真的进到「按住说话」。
///
/// 这里钉的是**触发通道**，不是浮层长什么样：曾经把 `GestureDetector(
/// onLongPressStart:)` 直接包在 `TextField` 外面，真机和测试里长按都没反应——
/// `EditableText` 自带的长按识别器先进竞技场并且胜出，外层回调永远等不到。
/// 换成 `VoiceHoldDetector`（`Listener` + 计时，不进竞技场）之后才通。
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

/// 按住输入框中心不放，返回这手势句柄供调用方决定何时松手。
///
/// 空输入框上盖着「轻点输入，长按说话」那层提示，指针落点要打在那一层上。
Future<TestGesture> _holdInput(WidgetTester tester, {Duration forDuration = kVoiceMinHold}) async {
  final gesture = await tester.startGesture(tester.getCenter(find.byType(TextField)));
  // 计时器要跨过阈值：判定发生在 `kVoiceMinHold` 之后。
  await tester.pump(forDuration + const Duration(milliseconds: 120));
  return gesture;
}

void main() {
  testWidgets('长按空输入框会进入按住说话', (tester) async {
    await _pump(tester, _controller());

    final gesture = await _holdInput(tester);
    expect(find.byType(VoiceHoldOverlay), findsOneWidget, reason: '长按后必须出现录音浮层');
    expect(find.text('松开发送'), findsOneWidget);

    await gesture.up();
    // 抬手后要等 `_startVoiceCapture` 里那段防误触延时走完，否则测试结束时
    // 计时器还挂着（测试环境没有真的麦克风，sink 不会自己结束）。
    await tester.pump(const Duration(milliseconds: 400));
  });

  testWidgets('输入框里有字时长按不抢手势', (tester) async {
    final controller = _controller();
    await _pump(tester, controller);

    await tester.enterText(find.byType(TextField), '正在编辑');
    await tester.pump();

    final gesture = await _holdInput(tester);
    // 有字时长按是选词/移动光标，不该冒出录音浮层。
    expect(find.byType(VoiceHoldOverlay), findsNothing);
    await gesture.up();
    await tester.pump();
  });

  testWidgets('只是点一下不会进入录音', (tester) async {
    await _pump(tester, _controller());

    // 按住时间短于阈值就抬手：用户是在点输入框打字。
    final gesture = await tester.startGesture(tester.getCenter(find.byType(TextField)));
    await tester.pump(const Duration(milliseconds: 120));
    expect(find.byType(VoiceHoldOverlay), findsNothing);
    await gesture.up();
    await tester.pump();
  });

  testWidgets('长按后立刻滑开就取消说话', (tester) async {
    await _pump(tester, _controller());

    // 阈值前就滑开：用户是在滚动，不该进录音。
    final gesture = await tester.startGesture(tester.getCenter(find.byType(TextField)));
    await gesture.moveBy(const Offset(0, -80));
    await tester.pump(kVoiceMinHold + const Duration(milliseconds: 120));
    expect(find.byType(VoiceHoldOverlay), findsNothing);
    await gesture.up();
    await tester.pump();
  });
}
