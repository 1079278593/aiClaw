/// 聊天展示模型。字段对齐 mobile/docs/api_shapes.md 第 3 节。
class ToolBlock {
  ToolBlock({
    required this.callId,
    required this.name,
    required this.arguments,
    this.result,
    this.isError = false,
  });

  final String callId;
  final String name;
  final String arguments;
  String? result;
  bool isError;
}

class DisplayMessage {
  DisplayMessage({
    required this.id,
    required this.role,
    this.text = '',
    this.reasoning = '',
    this.runId,
    this.transcribing = false,
    List<ToolBlock>? tools,
    List<ChatImage>? images,
  })  : tools = tools ?? [],
        images = images ?? [];

  final String id;
  final String role;
  String text;
  String reasoning;

  /// 这一条属于服务端哪一次 run。
  ///
  /// 非 final：发送时先摆一条空的助手气泡（那时还不知道 `runId`），
  /// 收到 `chatStart` 再把它认领过来。见 `SessionMachine.beginTurn`。
  String? runId;

  /// 语音占位气泡：正在等 `/api/asr/transcribe` 返回。
  ///
  /// 放在消息上而不是页面状态里，是因为它必须**占据真实的消息位置**
  /// （用户先看到自己那条气泡，识别完原地换成文字），
  /// 页面级的 loading 只能浮在别处，识别完成后消息会「跳」出来。
  bool transcribing;

  /// 识别失败。非空时气泡显示错误和重试按钮，`text` 为空。
  String? transcribeError;

  /// 服务端暂存的音频 id，用于失败重试。
  String? transcribeClipId;

  final List<ToolBlock> tools;
  final List<ChatImage> images;
}

class ChatImage {
  const ChatImage({required this.url, this.path});

  final String url;
  final String? path;

  bool get inline =>
      url.startsWith('data:') || url.startsWith('http://') || url.startsWith('https://');
}

class ThinkingChoice {
  const ThinkingChoice({required this.id, required this.label});

  final String id;
  final String label;
}

class ModelChoice {
  const ModelChoice({
    required this.id,
    required this.label,
    required this.vision,
    required this.thinking,
  });

  final String id;
  final String label;
  final bool vision;
  final List<ThinkingChoice> thinking;
}

class ServerConfig {
  ServerConfig({
    required this.availableProviders,
    required this.modelsByProvider,
    required this.defaultProvider,
    required this.defaultModel,
    required this.defaultThinkingEffort,
    required this.triliumEnabled,
    required this.authRequired,
    required this.accountId,
  });

  final List<String> availableProviders;
  final Map<String, List<ModelChoice>> modelsByProvider;
  final String defaultProvider;
  final String defaultModel;
  final String defaultThinkingEffort;
  final bool triliumEnabled;
  final bool authRequired;
  final String accountId;

  List<ModelChoice> modelsFor(String provider) => modelsByProvider[provider] ?? const [];

  ModelChoice? findModel(String provider, String modelId) {
    for (final model in modelsFor(provider)) {
      if (model.id == modelId) return model;
    }
    return null;
  }

  /// 当前 thinking 不在新模型列表中时，用第一项；列表为空则用默认档。
  String alignThinking(String provider, String modelId, String current) {
    final model = findModel(provider, modelId);
    final options = model?.thinking ?? const <ThinkingChoice>[];
    if (options.any((item) => item.id == current)) return current;
    if (options.isNotEmpty) return options.first.id;
    return defaultThinkingEffort;
  }

  factory ServerConfig.fromJson(Map<String, Object?> json) {
    final providers = json['providers'];
    final modelsByProvider = <String, List<ModelChoice>>{};
    if (providers is Map) {
      for (final entry in providers.entries) {
        final body = entry.value;
        if (body is! Map) continue;
        final models = body['models'];
        if (models is! List) continue;
        modelsByProvider['${entry.key}'] = [
          for (final raw in models)
            if (raw is Map) ModelChoice(
              id: '${raw['id'] ?? ''}',
              label: '${raw['label'] ?? raw['id'] ?? ''}',
              vision: raw['modal'] == 'vl',
              thinking: _thinkingOptions(raw),
            ),
        ];
      }
    }
    final available = json['availableProviders'];
    return ServerConfig(
      availableProviders: [
        for (final item in available is List ? available : const []) '$item',
      ],
      modelsByProvider: modelsByProvider,
      defaultProvider: '${json['defaultProvider'] ?? ''}',
      defaultModel: '${json['defaultModel'] ?? ''}',
      defaultThinkingEffort: '${json['defaultThinkingEffort'] ?? ''}',
      triliumEnabled: json['triliumEnabled'] == true,
      authRequired: json['authRequired'] == true,
      accountId: '${json['accountId'] ?? ''}',
    );
  }
}

List<ThinkingChoice> _thinkingOptions(Map raw) {
  final options = <ThinkingChoice>[];
  if (raw.containsKey('thinkingOff')) {
    options.add(const ThinkingChoice(id: 'off', label: 'off'));
  }
  final thinking = raw['thinking'];
  if (thinking is List) {
    for (final item in thinking) {
      if (item is! Map) continue;
      final id = '${item['id'] ?? ''}';
      if (id.isEmpty) continue;
      options.add(ThinkingChoice(id: id, label: '${item['label'] ?? id}'));
    }
  }
  return options;
}

List<DisplayMessage> parseHistory(Object? raw) {
  if (raw is! List) return [];
  final messages = <DisplayMessage>[];
  for (final item in raw) {
    if (item is! Map) continue;
    final role = '${item['role'] ?? ''}';
    final id = '${item['id'] ?? ''}';
    if (role == 'system' && id == 'meta') continue;
    if (role == 'tool') {
      final callId = '${item['tool_call_id'] ?? ''}';
      final result = _textOf(item['content']);
      var attached = false;
      for (final message in messages.reversed) {
        for (final tool in message.tools) {
          if (tool.callId == callId) {
            tool.result = result;
            attached = true;
            break;
          }
        }
        if (attached) break;
      }
      if (!attached) {
        messages.add(DisplayMessage(
          id: id.isEmpty ? 'tool-$callId' : id,
          role: 'assistant',
          tools: [
            ToolBlock(callId: callId, name: 'tool', arguments: '', result: result),
          ],
        ));
      }
      continue;
    }
    final tools = <ToolBlock>[];
    final calls = item['tool_calls'];
    if (calls is List) {
      for (final call in calls) {
        if (call is! Map) continue;
        final function = call['function'];
        final name = function is Map ? '${function['name'] ?? ''}' : '';
        final arguments = function is Map ? '${function['arguments'] ?? ''}' : '';
        tools.add(ToolBlock(
          callId: '${call['id'] ?? ''}',
          name: name,
          arguments: arguments,
        ));
      }
    }
    messages.add(DisplayMessage(
      id: id,
      role: role,
      text: _textOf(item['content']),
      reasoning: '${item['reasoning_content'] ?? ''}',
      tools: tools,
      images: _imagesOf(item['content']),
    ));
  }
  return _mergeToolTurns(messages);
}

/// 把一轮里「纯工具调用」的 assistant 行并入这一轮最后那条回答。
///
/// 历史里一轮落成多行：`assistant(tool_calls)`、若干 `tool` 结果、
/// `assistant(正文)`；而生成过程中它们全在**同一条** `DisplayMessage` 里。
/// 不合并的话，重新进入会话后气泡里的提案动作会被挂到正文为空的工具气泡上：
/// 关掉「显示过程」时那条气泡整条不画，动作就跟着消失。这就是「生成时有、
/// 重新进入后没了」的来源——同一个东西因为读的形态不同而位置不同。
///
/// 合并后一轮只剩一条 assistant：工具、正文都在上面，正文为空才不画。
List<DisplayMessage> _mergeToolTurns(List<DisplayMessage> messages) {
  final out = <DisplayMessage>[];
  var pending = <DisplayMessage>[];

  void flushPending() {
    out.addAll(pending);
    pending = <DisplayMessage>[];
  }

  for (final message in messages) {
    if (message.role != 'assistant') {
      flushPending();
      out.add(message);
      continue;
    }
    final bodyless = message.text.isEmpty && message.reasoning.isEmpty;
    if (bodyless && message.tools.isNotEmpty) {
      pending.add(message);
      continue;
    }
    if (pending.isNotEmpty) {
      // 工具在前、正文在后：和生成时累积的顺序一致。
      // 最后那条即使正文为空（被取消、只有工具）也照收，别把工具留在半空。
      final merged = pending;
      pending = <DisplayMessage>[];
      message.tools.insertAll(0, merged.expand((item) => item.tools));
      if (message.reasoning.isEmpty) {
        message.reasoning = merged
            .map((item) => item.reasoning)
            .firstWhere((text) => text.isNotEmpty, orElse: () => '');
      }
    }
    if (bodyless && message.tools.isEmpty) continue; // 空壳没有任何可见内容
    out.add(message);
  }
  flushPending();
  return out;
}

String _textOf(Object? content) {
  if (content == null) return '';
  if (content is String) return content;
  if (content is List) {
    final buffer = StringBuffer();
    for (final part in content) {
      if (part is! Map || part['type'] != 'text') continue;
      if (buffer.isNotEmpty) buffer.writeln();
      buffer.write(part['text'] ?? '');
    }
    return buffer.toString();
  }
  return '';
}

List<ChatImage> _imagesOf(Object? content) {
  if (content is! List) return const [];
  final images = <ChatImage>[];
  for (final part in content) {
    if (part is! Map || part['type'] != 'image_url') continue;
    final image = part['image_url'];
    if (image is! Map) continue;
    images.add(ChatImage(
      url: '${image['url'] ?? ''}',
      path: image['path'] as String?,
    ));
  }
  return images;
}

Map<String, Object?> chatMessagePayload({
  required String sessionId,
  required String content,
  required String provider,
  required String model,
  required String thinkingEffort,
  List<Map<String, String>>? images,
  String? previewPath,
  String? selectedPreviewText,
  String? threadPath,
  String? captureJob,
  String? focusPersonId,
}) {
  final payload = <String, Object?>{
    'type': 'chatMessage',
    'sessionId': sessionId,
    'content': content,
    'provider': provider,
    'model': model,
    'thinkingEffort': thinkingEffort,
  };
  if (images != null && images.isNotEmpty) payload['images'] = images;
  if (previewPath != null && previewPath.isNotEmpty) payload['previewPath'] = previewPath;
  if (selectedPreviewText != null && selectedPreviewText.isNotEmpty) {
    payload['selectedPreviewText'] = selectedPreviewText;
  }
  if (threadPath != null && threadPath.isNotEmpty) payload['threadPath'] = threadPath;
  if (captureJob != null && captureJob.isNotEmpty) payload['captureJob'] = captureJob;
  // 上一轮「这句话提到的人」选的是谁（plan_people_links §7）。
  if (focusPersonId != null && focusPersonId.isNotEmpty) {
    payload['focusPersonId'] = focusPersonId;
  }
  return payload;
}

/// 重新生成某一条回答的载荷。
///
/// 只带「哪一条」和这次的模型：提问内容由服务端从会话里取，客户端不重发，
/// 免得同一句话在 jsonl 里存两遍（见服务端 `reuseUserMessage`）。
Map<String, Object?> regeneratePayload({
  required String sessionId,
  required String messageId,
  required String provider,
  required String model,
  required String thinkingEffort,
}) => {
  'type': 'regenerateMessage',
  'sessionId': sessionId,
  'messageId': messageId,
  'provider': provider,
  'model': model,
  'thinkingEffort': thinkingEffort,
};
