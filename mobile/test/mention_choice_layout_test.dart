import 'package:aiclaw_mobile/src/app_controller.dart';
import 'package:aiclaw_mobile/ui/chat_page.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 「这句话提到的人」候选条（plan_people_links §7）。
///
/// 窄屏最容易出问题的地方：候选名字带括号说明后很长，五个人一排就会溢出。
/// 这条测试盯住「不出溢出」与「点得到人」两件事。
void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  for (final size in const [Size(320, 640), Size(400, 900)]) {
    testWidgets('候选条在 ${size.width.toInt()} 宽不出溢出，且点得到人', (tester) async {
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final controller = AppController()
        ..baseUrl = 'http://x'
        ..token = 't';
      final machine = controller.machine..selectSession('s1');
      machine.runtimeOf('s1').isStreaming = true;
      machine.runtimeOf('s1').pendingMention = {
        'type': 'personMentionChoice',
        'labels': ['小雨'],
        'candidates': [
          {'personId': 'p1', 'name': '林雨', 'relation': '同事', 'linkType': '朋友'},
          {'personId': 'p2', 'name': '苏小满', 'relation': '大学同学', 'linkType': ''},
          {'personId': 'p3', 'name': '一个名字很长的人', 'relation': '', 'linkType': ''},
        ],
      };

      await tester.pumpWidget(MaterialApp(
        home: ChatPage(controller: controller, sessionId: 's1'),
      ));
      await tester.pump();

      final error = tester.takeException();
      expect(error, isNull, reason: '窄屏出现布局溢出：$error');
      expect(find.textContaining('林雨'), findsOneWidget);

      await tester.tap(find.textContaining('林雨'));
      await tester.pump();
      expect(machine.current?.selectedFocusPersonId, 'p1');
      expect(machine.current?.pendingMention, isNull);
    });
  }

  testWidgets('没有候选时不画这一条', (tester) async {
    final controller = AppController()
      ..baseUrl = 'http://x'
      ..token = 't';
    final machine = controller.machine..selectSession('s1');
    expect(machine.runtimeOf('s1').pendingMention, isNull);

    await tester.pumpWidget(MaterialApp(
      home: ChatPage(controller: controller, sessionId: 's1'),
    ));
    await tester.pump();
    expect(find.text('这句话提到的是谁？'), findsNothing);
  });
}
