import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:aiclaw_mobile/src/api_client.dart';
import 'package:aiclaw_mobile/src/asr_client.dart';
import 'package:flutter_test/flutter_test.dart';

/// 起一个本地 HTTP 服务充当 aiclaw 服务端，验证客户端的请求形状与解析。
///
/// 这里刻意不 mock `ApiClient`：要验证的正是 multipart 的字段名、返回值解析
/// 这类**线上契约**，mock 掉就等于把契约一起 mock 了。
Future<HttpServer> _serve(
  Future<void> Function(HttpRequest request) handle,
) async {
  final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
  server.listen((request) async {
    await handle(request);
  });
  return server;
}

Uint8List _bytes() => Uint8List.fromList(List.filled(64, 7));

void main() {
  test('status 为 ready 时可用，未开启时不可用', () async {
    var ready = true;
    final server = await _serve((request) async {
      request.response
        ..statusCode = 200
        ..write(jsonEncode({'enabled': true, 'ready': ready, 'minAudioMs': 300}));
      await request.response.close();
    });
    addTearDown(() => server.close(force: true));
    final base = 'http://127.0.0.1:${server.port}';
    final client = AsrClient(ApiClient());

    expect(await client.available(base, token: 't'), true);
    ready = false;
    expect(await client.available(base, token: 't'), false);
  });

  test('status 返回 404 时按不可用处理，而不是抛异常', () async {
    final server = await _serve((request) async {
      request.response.statusCode = 404;
      await request.response.close();
    });
    addTearDown(() => server.close(force: true));
    final client = AsrClient(ApiClient());
    expect(
      await client.available('http://127.0.0.1:${server.port}', token: 't'),
      false,
    );
  });

  test('转写请求用 file 字段发 multipart，并解析出文本', () async {
    String? contentType;
    String? body;
    final server = await _serve((request) async {
      contentType = request.headers.value(HttpHeaders.contentTypeHeader);
      body = await utf8.decodeStream(request);
      request.response
        ..statusCode = 200
        ..write(jsonEncode({'text': ' 今天开会 ', 'skipped': null}));
      await request.response.close();
    });
    addTearDown(() => server.close(force: true));

    final client = AsrClient(ApiClient());
    final outcome = await client.transcribe(
      'http://127.0.0.1:${server.port}',
      token: 'tok',
      bytes: _bytes(),
      filename: 'voice.m4a',
    );

    expect(outcome.ok, true);
    expect(outcome.text, '今天开会');
    expect(contentType, contains('multipart/form-data'));
    expect(body, contains('name="file"'));
    expect(body, contains('filename="voice.m4a"'));
  });

  test('识别失败保留 clipId 供重试', () async {
    final server = await _serve((request) async {
      request.response
        ..statusCode = 502
        ..write(jsonEncode({
          'error': '语音识别失败',
          'code': 'upstream',
          'clipId': '0123456789abcdef',
        }));
      await request.response.close();
    });
    addTearDown(() => server.close(force: true));

    final client = AsrClient(ApiClient());
    final outcome = await client.transcribe(
      'http://127.0.0.1:${server.port}',
      token: 'tok',
      bytes: _bytes(),
      filename: 'voice.m4a',
    );

    expect(outcome.ok, false);
    expect(outcome.failure!.message, '语音识别失败');
    expect(outcome.failure!.clipId, '0123456789abcdef');
    expect(outcome.failure!.canRetry, true);
  });

  test('410 表示副本过期，不给重试机会', () async {
    final server = await _serve((request) async {
      request.response
        ..statusCode = 410
        ..write(jsonEncode({'error': '音频已过期', 'code': 'clip_gone'}));
      await request.response.close();
    });
    addTearDown(() => server.close(force: true));

    final client = AsrClient(ApiClient());
    final outcome = await client.retry(
      'http://127.0.0.1:${server.port}',
      token: 'tok',
      clipId: '0123456789abcdef',
    );

    expect(outcome.ok, false);
    expect(outcome.failure!.expired, true);
    expect(outcome.failure!.canRetry, false);
  });

  test('静音返回空文本但不是错误', () async {
    final server = await _serve((request) async {
      request.response
        ..statusCode = 200
        ..write(jsonEncode({'text': '', 'skipped': 'silent'}));
      await request.response.close();
    });
    addTearDown(() => server.close(force: true));

    final client = AsrClient(ApiClient());
    final outcome = await client.transcribe(
      'http://127.0.0.1:${server.port}',
      token: 'tok',
      bytes: _bytes(),
      filename: 'voice.m4a',
    );

    expect(outcome.ok, true);
    expect(outcome.isEmpty, true);
    expect(outcome.skipped, 'silent');
  });

  test('重试打到 /api/asr/transcribe/<clipId>', () async {
    String? path;
    final server = await _serve((request) async {
      path = request.uri.path;
      request.response
        ..statusCode = 200
        ..write(jsonEncode({'text': '重试成功'}));
      await request.response.close();
    });
    addTearDown(() => server.close(force: true));

    final client = AsrClient(ApiClient());
    final outcome = await client.retry(
      'http://127.0.0.1:${server.port}',
      token: 'tok',
      clipId: 'abcdef0123456789',
    );

    expect(outcome.text, '重试成功');
    expect(path, '/api/asr/transcribe/abcdef0123456789');
  });

  // 这条钉的是「不要把内部错误码当文案」。
  // 之前服务端返回 409 `asr_disabled`，气泡里就原样显示 asr_disabled，
  // 用户完全看不懂是服务端没开开关。
  test('409 asr_disabled 翻成中文说明，而不是原样显示错误码', () async {
    final server = await _serve((request) async {
      request.response
        ..statusCode = 409
        ..write(jsonEncode({'error': 'asr_disabled'}));
      await request.response.close();
    });
    addTearDown(() => server.close(force: true));

    final client = AsrClient(ApiClient());
    final outcome = await client.transcribe(
      'http://127.0.0.1:${server.port}',
      token: 'tok',
      bytes: _bytes(),
      filename: 'voice.m4a',
    );

    expect(outcome.failure!.message, isNot(contains('asr_disabled')));
    expect(outcome.failure!.message, contains('未开启语音识别'));
  });

  // 请求挂住时必须有终点：否则占位气泡永远停在「正在识别」。
  test('服务端不响应时不会一直等，会抛超时', () async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    // 故意不关闭响应：模拟连接被中间设备吞掉 / 服务端卡住。
    server.listen((request) {});

    final client = AsrClient(ApiClient(timeout: const Duration(milliseconds: 300), uploadTimeout: const Duration(milliseconds: 300)));
    await expectLater(
      () => client.transcribe(
        'http://127.0.0.1:${server.port}',
        token: 'tok',
        bytes: _bytes(),
        filename: 'voice.m4a',
      ),
      throwsA(isA<ApiException>()),
    );
  }, timeout: const Timeout(Duration(seconds: 20)));
}
