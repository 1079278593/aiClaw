import 'package:aiclaw_mobile/src/app_controller.dart';
import 'package:aiclaw_mobile/src/chat_models.dart';
import 'package:aiclaw_mobile/ui/ai_theme.dart';
import 'package:aiclaw_mobile/ui/chat_page.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 两家提供商：一家两个模型（其中一个支持看图、带三档思考），一家一个模型。
Map<String, Object?> _configJson() => {
      'availableProviders': ['deepseek', 'zai'],
      'defaultProvider': 'deepseek',
      'defaultModel': 'ds-v4-flash',
      'defaultThinkingEffort': 'high',
      'providers': {
        'deepseek': {
          'models': [
            {
              'id': 'ds-v4-flash',
              'label': 'V4 Flash',
              'thinkingOff': true,
              'thinking': [
                {'id': 'low', 'label': 'low'},
                {'id': 'high', 'label': 'high'},
                {'id': 'max', 'label': 'max'},
              ],
            },
            {
              'id': 'ds-vl',
              'label': 'V4 VL',
              'modal': 'vl',
              'thinkingOff': true,
              'thinking': [
                {'id': 'low', 'label': 'low'},
                {'id': 'high', 'label': 'high'},
              ],
            },
          ],
        },
        'zai': {
          'models': [
            {'id': 'glm-5.3', 'label': 'GLM 5.3'},
          ],
        },
      },
    };

AppController _controller() {
  final controller = AppController()
    ..config = ServerConfig.fromJson(_configJson())
    ..baseUrl = 'http://x';
  controller.machine.selectSession('s1');
  return controller;
}

Future<void> _openSheet(WidgetTester tester, AppController controller, {Size size = const Size(400, 900)}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  await tester.pumpWidget(MaterialApp(
    theme: aiTheme(controller),
    home: ChatPage(controller: controller, sessionId: 's1'),
  ));
  await tester.pump();
  // AppBar 上的调音叉就是模型入口。
  await tester.tap(find.byIcon(Icons.tune));
  // 不用 pumpAndSettle：聊天页里输入框光标一直在闪，永远 settle 不了。
  for (var i = 0; i < 8; i += 1) {
    await tester.pump(const Duration(milliseconds: 60));
  }
}

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  testWidgets('模型弹层是左右结构：提供商在左，模型在右', (tester) async {
    final controller = _controller();
    await _openSheet(tester, controller);

    expect(tester.takeException(), isNull);
    final providerX = tester.getTopLeft(find.text('deepseek')).dx;
    final modelX = tester.getTopLeft(find.text('V4 Flash')).dx;
    expect(providerX, lessThan(modelX), reason: '提供商应在模型左边，不是上下堆叠');

    // 同一家提供商的另一个模型也在这一栏里。
    expect(find.text('V4 VL'), findsOneWidget);
    // 另一家的模型不应出现，否则还是「一长条混在一起」。
    expect(find.text('GLM 5.3'), findsNothing);
  });

  testWidgets('思考档位做成胶囊，横排在模型下方而不是又一个竖列表', (tester) async {
    final controller = _controller();
    await _openSheet(tester, controller);

    expect(find.text('思考档位'), findsOneWidget);
    final modelY = tester.getCenter(find.text('V4 Flash')).dy;
    final lowY = tester.getCenter(find.text('low')).dy;
    expect(lowY, greaterThan(modelY), reason: '档位属于模型，应在其下方');

    // low / high / max 三个胶囊横向排开，处在同一行。
    final low = tester.getRect(find.text('low'));
    final high = tester.getRect(find.text('high'));
    final max = tester.getRect(find.text('max'));
    expect((low.center.dy - high.center.dy).abs(), lessThan(2));
    expect((high.center.dy - max.center.dy).abs(), lessThan(2));
    expect(low.center.dx, lessThan(high.center.dx));
    expect(high.center.dx, lessThan(max.center.dx));
  });

  testWidgets('换提供商时右栏跟着换，模型和档位一起变', (tester) async {
    final controller = _controller();
    await _openSheet(tester, controller);

    await tester.tap(find.text('zai'));
    for (var i = 0; i < 6; i += 1) {
      await tester.pump(const Duration(milliseconds: 60));
    }

    expect(find.text('GLM 5.3'), findsOneWidget);
    expect(find.text('V4 Flash'), findsNothing);
    // 这家模型没配 thinking，整块档位区应当收起来，不留一个空标题。
    expect(find.text('思考档位'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('320 窄屏不溢出', (tester) async {
    final controller = _controller();
    await _openSheet(tester, controller, size: const Size(320, 640));

    expect(tester.takeException(), isNull);
    expect(find.text('deepseek'), findsOneWidget);
    expect(find.text('V4 Flash'), findsOneWidget);
  });

  testWidgets('点选模型后勾落在新的那一行', (tester) async {
    final controller = _controller();
    await _openSheet(tester, controller);

    double checkX() => tester.getCenter(find.byIcon(Icons.check)).dx;
    expect(checkX(), greaterThan(tester.getCenter(find.text('V4 Flash')).dx));

    await tester.tap(find.text('V4 VL'));
    for (var i = 0; i < 6; i += 1) {
      await tester.pump(const Duration(milliseconds: 60));
    }

    expect(controller.draftModel, 'ds-vl');
    // 勾跟着移到 VL 那一行：位置仍在右栏，且和 VL 同一水平线。
    expect(
      (tester.getCenter(find.byIcon(Icons.check)).dy -
              tester.getCenter(find.text('V4 VL')).dy)
          .abs(),
      lessThan(2),
    );
  });
}
