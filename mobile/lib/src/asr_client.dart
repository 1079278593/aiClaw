import 'dart:typed_data';

import 'api_client.dart';

/// `/api/asr/*` 的客户端。
///
/// 服务端只做「音频 → 文本」，音频要不要长期保存由调用方走原有上传接口。
/// 识别失败时服务端会留一份 TTL 很短的副本并给出 [AsrFailure.clipId]，
/// 客户端拿它重试即可，用户不用重说一遍。
class AsrClient {
  AsrClient(this.api);

  final ApiClient api;

  /// 语音识别是否可用。服务端 `asr.enabled` 为 false 时返回 false，
  /// 调用方据此把语音入口置灰或直接跳过，不要让它变成一次必败的请求。
  Future<bool> available(String baseUrl, {required String token}) async {
    final result = await api.getJsonAllowError(
      apiUri(baseUrl, '/api/asr/status'),
      token: token,
    );
    if (result.statusCode != 200) return false;
    return result.body['ready'] == true;
  }

  /// 上传一段音频换文本。
  ///
  /// [bytes] 是录音文件内容，[filename] 必须带正确后缀（服务端按后缀白名单校验）。
  /// 返回的 [AsrOutcome.text] 为空表示「静音」或「太短」这类正常跳过，
  /// 不需要当错误提示用户。
  Future<AsrOutcome> transcribe(
    String baseUrl, {
    required String token,
    required Uint8List bytes,
    required String filename,
    String mime = 'audio/mp4',
  }) async {
    final result = await api.postMultipartAllowError(
      apiUri(baseUrl, '/api/asr/transcribe'),
      token: token,
      fields: const {},
      files: [(filename: filename, bytes: bytes, mime: mime)],
      fileField: 'file',
    );
    return _parse(result);
  }

  /// 重试服务端暂存的那段音频。
  Future<AsrOutcome> retry(String baseUrl, {required String token, required String clipId}) async {
    final result = await api.sendJsonAllowError(
      'POST',
      apiUri(baseUrl, '/api/asr/transcribe/$clipId'),
      token: token,
    );
    return _parse(result);
  }

  AsrOutcome _parse(ApiResult result) {
    final text = '${result.body['text'] ?? ''}'.trim();
    if (result.statusCode == 200) {
      return AsrOutcome(text: text, skipped: result.body['skipped'] as String?);
    }
    // 409 = 服务端没开；410 = 临时副本过期。两者都不是「网络故障」，
    // 提示语要区分开，否则用户会一直点重试。
    final code = '${result.body['code'] ?? ''}';
    return AsrOutcome(
      text: '',
      failure: AsrFailure(
        message: '${result.body['error'] ?? '识别失败'}',
        statusCode: result.statusCode,
        clipId: result.body['clipId'] as String?,
        expired: result.statusCode == 410 || code == 'clip_gone',
      ),
    );
  }
}

/// 一次识别的结果。[text] 非空才代表真的识别到了话。
class AsrOutcome {
  const AsrOutcome({required this.text, this.skipped, this.failure});

  final String text;

  /// `silent` / `too_short`：服务端正常跳过，界面静默丢弃即可。
  final String? skipped;

  final AsrFailure? failure;

  bool get ok => failure == null;

  /// 没说话或太短。不是错误，不该弹提示。
  bool get isEmpty => text.isEmpty;
}

class AsrFailure {
  const AsrFailure({
    required this.message,
    required this.statusCode,
    this.clipId,
    this.expired = false,
  });

  final String message;
  final int statusCode;

  /// 服务端暂存的音频 id，可用于重试。
  final String? clipId;

  /// 临时副本已过期，重试也没用，只能重录。
  final bool expired;

  bool get canRetry => clipId != null && !expired;
}
