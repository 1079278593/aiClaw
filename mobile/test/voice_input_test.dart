import 'package:aiclaw_mobile/ui/voice_input.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('appendTranscript', () {
    test('接在中文后面不加空格', () {
      expect(appendTranscript('今天', '开会'), '今天开会');
    });

    test('英文单词之间补一个空格', () {
      expect(appendTranscript('hello', 'world'), 'hello world');
    });

    test('中文后面接英文，不补空格', () {
      expect(appendTranscript('用的是', 'funasr'), '用的是funasr');
    });

    test('已有文字为空时直接用识别结果', () {
      expect(appendTranscript('', '新的一句'), '新的一句');
      expect(appendTranscript('已有', '   '), '已有');
    });

    test('识别结果前后空白被去掉', () {
      expect(appendTranscript('', '  有空格  '), '有空格');
    });

    test('数字后面接英文也补空格', () {
      expect(appendTranscript('第3', 'point'), '第3 point');
    });
  });

  group('shouldCancelVoice', () {
    test('上滑超过屏高 12% 算取消', () {
      expect(shouldCancelVoice(-200, 800), true);
    });

    test('小幅上滑不算取消', () {
      expect(shouldCancelVoice(-20, 800), false);
    });

    test('往下滑永远不算取消', () {
      expect(shouldCancelVoice(300, 800), false);
    });

    test('阈值随屏高缩放', () {
      // 120pt 在大屏（1000）上不够，在小屏（600）上够了。
      expect(shouldCancelVoice(-120, 1000), false);
      expect(shouldCancelVoice(-120, 600), true);
    });
  });

  group('音量归一化', () {
    test('静音压到 0', () {
      expect(normalizeVoiceLevel(-60), 0);
    });

    test('正常说话落在中间偏上，不顶满', () {
      final level = normalizeVoiceLevel(-30);
      expect(level, greaterThan(0.4));
      expect(level, lessThan(0.9));
    });

    test('很响也封顶在 1', () {
      expect(normalizeVoiceLevel(0), 1);
    });

    test('非法值当静音', () {
      expect(normalizeVoiceLevel(double.nan), 0);
      expect(normalizeVoiceLevel(double.negativeInfinity), 0);
    });
  });

  group('isVoiceTooShort', () {
    test('低于 300ms 视为误触', () {
      expect(isVoiceTooShort(const Duration(milliseconds: 120)), true);
      expect(isVoiceTooShort(const Duration(milliseconds: 299)), true);
    });

    test('到阈值就不算误触', () {
      expect(isVoiceTooShort(const Duration(milliseconds: 300)), false);
      expect(isVoiceTooShort(const Duration(seconds: 2)), false);
    });
  });

  test('录音时长格式化', () {
    expect(formatVoiceDuration(Duration.zero), '0:00');
    expect(formatVoiceDuration(const Duration(seconds: 7)), '0:07');
    expect(formatVoiceDuration(const Duration(seconds: 65)), '1:05');
  });

  testWidgets('三点动效会持续刷新', (tester) async {
    await tester.pumpWidget(const MaterialApp(home: Scaffold(body: TypingDots())));
    final first = tester.widget<Opacity>(find.byType(Opacity).first).opacity;
    await tester.pump(const Duration(milliseconds: 200));
    final second = tester.widget<Opacity>(find.byType(Opacity).first).opacity;
    expect(first, isNot(second));
  });

  testWidgets('占位行显示文案和三点', (tester) async {
    await tester.pumpWidget(
      const MaterialApp(home: Scaffold(body: TranscribingPlaceholder())),
    );
    expect(find.text('正在识别'), findsOneWidget);
    expect(find.byType(TypingDots), findsOneWidget);
  });

  testWidgets('失败行没有 clipId 时不显示重试', (tester) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(
          body: TranscribeFailure(message: '识别失败'),
        ),
      ),
    );
    expect(find.text('识别失败'), findsOneWidget);
    expect(find.text('重试'), findsNothing);
    expect(find.text('放弃'), findsNothing);
  });

  testWidgets('失败行有重试和放弃时都能点', (tester) async {
    var retried = 0;
    var discarded = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: TranscribeFailure(
            message: '识别失败',
            onRetry: () => retried += 1,
            onDiscard: () => discarded += 1,
          ),
        ),
      ),
    );
    await tester.tap(find.text('重试'));
    await tester.tap(find.text('放弃'));
    expect(retried, 1);
    expect(discarded, 1);
  });

  testWidgets('浮层在录音时显示松开发送和时长', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Stack(
            children: [
              const SizedBox.expand(),
              VoiceHoldOverlay(
                elapsed: const Duration(seconds: 3),
                cancelling: false,
                transcribing: false,
              ),
            ],
          ),
        ),
      ),
    );
    expect(find.text('松开发送'), findsOneWidget);
    expect(find.text('0:03'), findsOneWidget);
    // 录音时显示音波而不是一个静态话筒图标：用户要能看出「人在说话」。
    expect(find.byType(VoiceWave), findsOneWidget);
  });

  testWidgets('音波随音量变高，静音时也有呼吸', (tester) async {
    final level = ValueNotifier<double>(0);
    addTearDown(level.dispose);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(body: Center(child: VoiceWave(color: const Color(0xFF000000), level: level))),
      ),
    );

    /// 当前画出来的最高一根。
    double tallest() {
      final bars = find.descendant(
        of: find.byType(VoiceWave),
        matching: find.byType(Container),
      );
      var value = 0.0;
      for (final element in bars.evaluate()) {
        final box = element.renderObject as RenderBox?;
        if (box == null || !box.hasSize) continue;
        if (box.size.width > 4) continue;
        if (box.size.height > value) value = box.size.height;
      }
      return value;
    }

    await tester.pump(const Duration(milliseconds: 300));
    expect(tester.takeException(), isNull);
    final quiet = tallest();
    // 静音不该是一条零高的线：保留一点呼吸，才看得出「还在录」。
    expect(quiet, greaterThan(0));

    level.value = 1;
    await tester.pump(const Duration(milliseconds: 300));
    expect(tester.takeException(), isNull);
    expect(tallest(), greaterThan(quiet),
        reason: '收到声音时波形要明显抬起来');
    // 盒子是 32，任何一根都不该把它撑破。
    expect(tester.getSize(find.byType(VoiceWave)).height, 32);
  });

  testWidgets('浮层在上滑取消区时改文案', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Stack(
            children: [
              const SizedBox.expand(),
              VoiceHoldOverlay(
                elapsed: const Duration(seconds: 3),
                cancelling: true,
                transcribing: false,
              ),
            ],
          ),
        ),
      ),
    );
    expect(find.text('松开取消'), findsOneWidget);
  });

  testWidgets('等识别时浮层不说松开发送', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Stack(
            children: [
              const SizedBox.expand(),
              VoiceHoldOverlay(
                elapsed: const Duration(seconds: 3),
                cancelling: false,
                transcribing: true,
              ),
            ],
          ),
        ),
      ),
    );
    expect(find.text('正在识别'), findsOneWidget);
    expect(find.text('松开发送'), findsNothing);
  });

  testWidgets('320 宽屏上浮层不溢出', (tester) async {
    tester.view.physicalSize = const Size(320 * 3, 640 * 3);
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Stack(
            children: [
              const SizedBox.expand(),
              VoiceHoldOverlay(
                elapsed: const Duration(seconds: 65),
                cancelling: false,
                transcribing: false,
              ),
            ],
          ),
        ),
      ),
    );
    expect(tester.takeException(), isNull);
  });
}
