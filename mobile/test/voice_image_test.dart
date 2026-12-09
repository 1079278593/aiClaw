import 'dart:typed_data';

import 'package:aiclaw_mobile/src/app_controller.dart';
import 'package:aiclaw_mobile/src/chat_models.dart';
import 'package:aiclaw_mobile/src/live_socket.dart';
import 'package:flutter_test/flutter_test.dart';

/// 先选图再说话，图片要跟着语音这条一起发。
///
/// 曾经的表现：手打会带上草稿图片，语音不会——气泡上也没图，请求里也没有。
/// 原因是语音走的是「先建占位气泡、识别完再发」，而请求读的是 `draftImages`，
/// 那时草稿已经被清掉，于是同一条消息两种结果。
class _FakeSocket extends LiveSocket {
  _FakeSocket() : super(onMessage: (_) {}, onAuthRejected: () {}, onStatus: (_) {});

  final List<Map<String, Object?>> sent = [];

  @override
  bool get isOpen => true;

  @override
  void send(Map<String, Object?> message) => sent.add(message);
}

void main() {
  test('语音气泡在创建时就带上草稿图片', () {
    final socket = _FakeSocket();
    final controller = AppController(liveSocket: socket);
    controller.machine.selectSession('s1');
    controller.draftImages.add(
      const ChatImage(url: 'data:image/png;base64,AAA', path: 'clipboard:a.png'),
    );

    final id = controller.beginVoiceMessage(
      sessionId: 's1',
      bytes: Uint8List.fromList([1, 2, 3]),
    );

    expect(id, isNotNull);
    final bubble = controller.machine.runtimeOf('s1').messages.last;
    expect(bubble.transcribing, isTrue);
    // 气泡上立刻就能看到这张图，不用等识别回来。
    expect(bubble.images, hasLength(1));
    expect(bubble.images.single.path, 'clipboard:a.png');
  });
}
