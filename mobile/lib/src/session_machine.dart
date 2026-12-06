import 'package:flutter/foundation.dart';

import 'chat_models.dart';

/// 多会话运行时。行为以 mobile/docs/session_runtime.md 为准。
class SessionMachine {
  final Map<String, SessionRuntime> cache = {};
  String? currentSessionId;
  String? sessionLoadRequestId;
  String? connectionError;
  bool permissionVisible = false;
  final List<Map<String, Object?>> outbound = [];

  /// 界面或 WebSocket 发送出口。测试可只读 [outbound]。
  void Function(Map<String, Object?> message)? onSend;
  void Function()? onChanged;

  int _requestSerial = 0;

  SessionRuntime? get current =>
      currentSessionId == null ? null : cache[currentSessionId!];

  SessionRuntime runtimeOf(String sessionId) =>
      cache.putIfAbsent(sessionId, SessionRuntime.new);

  void selectSession(String sessionId) {
    permissionVisible = false;
    currentSessionId = sessionId;
    final runtime = runtimeOf(sessionId);
    final pending = List<Map<String, Object?>>.of(runtime.pendingEvents);
    runtime.pendingEvents.clear();
    for (final event in pending) {
      _apply(runtime, event);
    }
    permissionVisible = runtime.pendingPermission != null;
    sessionLoadRequestId = 'join-${++_requestSerial}';
    _send({
      'type': 'joinSession',
      'sessionId': sessionId,
      'requestId': sessionLoadRequestId,
    });
    _emit();
  }

  void onServerMessage(Map<String, Object?> event) {
    final type = event['type'] as String?;
    if (type == 'connected' || type == 'pong') {
      _emit();
      return;
    }
    if (type == 'sessionLoaded') {
      _applySessionLoaded(event);
      _emit();
      return;
    }
    final sessionId = event['sessionId'] as String?;
    if (type == 'error' && sessionId == null) {
      connectionError = event['message'] as String? ?? '连接错误';
      _emit();
      return;
    }
    if (sessionId == null) {
      _emit();
      return;
    }
    final runtime = runtimeOf(sessionId);
    if (sessionId != currentSessionId) {
      runtime.pendingEvents.add(event);
      _emit();
      return;
    }
    _apply(runtime, event);
    _emit();
  }

  void respondPermission(bool allowed) {    final runtime = current;
    final pending = runtime?.pendingPermission;
    if (runtime == null || pending == null) return;
    _send({
      'type': 'toolPermissionResponse',
      'requestId': pending['requestId'],
      'allowed': allowed,
    });
    runtime.pendingPermission = null;
    permissionVisible = false;
    _emit();
  }

  void cancelCurrent() {
    final sessionId = currentSessionId;
    final runtime = current;
    if (sessionId == null || runtime == null) return;
    _send({'type': 'cancelChat', 'sessionId': sessionId});
    // 还在等服务端开跑的阶段就取消：服务端可能压根没起这一轮，
    // 那条占位气泡就等不到 `chatCancelled` 来收尾，这里直接撤掉。
    if (runtime.awaitingReply && !runtime.isStreaming) {
      abandonTurn(sessionId);
    }
    final pending = runtime.pendingPermission;
    if (pending != null) {
      _send({
        'type': 'toolPermissionResponse',
        'requestId': pending['requestId'],
        'allowed': false,
      });
      runtime.pendingPermission = null;
      permissionVisible = false;
    }
    _emit();
  }

  void setWritePermission(bool enabled) {
    _send({'type': 'setWritePermission', 'enabled': enabled});
    _emit();
  }

  /// 重新生成：本地先截掉这条回答及之后的内容，再把「正在生成」摆好，最后发。
  ///
  /// 本地先裁的理由和 `beginTurn` 一样：服务端要先把截断和重跑都做完才会推流，
  /// 中间那段时间如果还挂着旧回答，用户按了「重新生成」却看见老内容不动，
  /// 会以为没生效。这里立刻让它消失，空位由新的占位气泡接手。
  ///
  /// 截断点取「这条 assistant 之前」：它前面那条 user 提问要留着，
  /// 服务端会拿它再问一次，不新增一条一样的提问。
  bool regenerate(String sessionId, String messageId, Map<String, Object?> payload) {
    final runtime = runtimeOf(sessionId);
    if (runtime.isBusy) return false;
    final index = runtime.messages.indexWhere((message) => message.id == messageId);
    if (index < 0) return false;
    if (runtime.messages[index].role != 'assistant') return false;
    runtime.messages.removeRange(index, runtime.messages.length);
    beginTurn(sessionId);
    _send(payload);
    _emit();
    return true;
  }

  /// 人在候选条上点了一个人（plan_people_links §7）。
  ///
  /// 只清本地状态：下一轮发送时带上 [selectedFocusPersonId]，由服务端写进会话。
  /// 这里**不**立即发消息——人可能只是先确认一下，接着自己写下一句。
  void chooseMentionPerson(String personId) {
    final runtime = current;
    if (runtime == null) return;
    runtime.selectedFocusPersonId = personId;
    runtime.pendingMention = null;
    _emit();
  }

  /// 关掉候选条而不选：这一轮就按「没有卡片」处理。
  void dismissMentionChoice() {
    final runtime = current;
    if (runtime == null) return;
    runtime.pendingMention = null;
    _emit();
  }

  /// 用户主动退出。未决权限发送拒绝。
  void logout() {
    for (final runtime in cache.values) {
      final pending = runtime.pendingPermission;
      if (pending == null) continue;
      _send({
        'type': 'toolPermissionResponse',
        'requestId': pending['requestId'],
        'allowed': false,
      });
      runtime.pendingPermission = null;
    }
    permissionVisible = false;
    _emit();
  }

  void _applySessionLoaded(Map<String, Object?> event) {
    if (event['requestId'] != sessionLoadRequestId) return;
    final session = event['session'];
    if (session is! Map) return;
    final sessionId = session['id'] as String?;
    if (sessionId == null) return;
    final runtime = runtimeOf(sessionId);
    runtime.title = session['title'] as String?;
    // 会话历史里记的模型先照收。是否采用它由 `AppController.adoptSession` 决定：
    // 这一层只管「会话自己说了什么」，不该知道用户偏好。
    runtime.lastProvider = session['lastProvider'] as String?;
    runtime.lastModel = session['lastModel'] as String?;
    runtime.lastThinkingEffort = session['lastThinkingEffort'] as String?;
    final experts = session['experts'];
    runtime.experts = experts is List
        ? experts.whereType<String>().toList(growable: false)
        : null;
    final snapshot = parseHistory(session['messages']);
    if (!runtime.isStreaming && snapshot.length != runtime.messages.length) {
      _adoptSnapshot(runtime, snapshot);
    }
  }

  /// 条数不同时用快照替换。快照若只是本地列表的前缀，末尾尚未落盘的本地用户消息保留。
  void _adoptSnapshot(SessionRuntime runtime, List<DisplayMessage> snapshot) {
    final local = runtime.messages;
    if (snapshot.length < local.length && _samePrefix(local, snapshot)) {
      final extra = local.sublist(snapshot.length);
      if (extra.every((message) => message.id.startsWith('local-'))) {
        local
          ..clear()
          ..addAll(snapshot)
          ..addAll(extra);
        return;
      }
    }
    local
      ..clear()
      ..addAll(snapshot);
  }

  bool _samePrefix(List<DisplayMessage> local, List<DisplayMessage> snapshot) {
    for (var index = 0; index < snapshot.length; index++) {
      if (local[index].id != snapshot[index].id) return false;
    }
    return true;
  }

  void _apply(SessionRuntime runtime, Map<String, Object?> event) {
    final type = event['type'] as String?;
    if (type == 'error') {
      _applyError(runtime, event);
      return;
    }
    if (type == 'chatStart') {
      runtime.currentRunId = event['runId'] as String?;
      runtime.lastSequence = (event['sequence'] as num?)?.toInt() ?? 0;
      runtime.isStreaming = true;
      // 发送时（`beginTurn`）已经就地放了一条空的助手气泡，就是为了让「等待
      // 生成」有一个稳定的落点。这里复用它，不要再插一条新的：
      //
      // 以前每次都是在这里 `messages.add`，而用户气泡和它之间隔着一次网络往返。
      // 那段时间列表里只有一条自己发的消息，等 `chatStart` 到了才冒出第二条——
      // 界面上就是「发完什么都不动，然后闪了一下，再开始输出」。换成复用之后，
      // 气泡在按发送的那一帧就存在，位置、朝向、宽度全程不变。
      final placeholder = _takeAwaitingBubble(runtime);
      if (placeholder != null) {
        placeholder.runId = event['runId'] as String?;
        return;
      }
      runtime.messages.add(DisplayMessage(
        id: 'run-${event['runId']}',
        role: 'assistant',
        runId: event['runId'] as String?,
      ));
      return;
    }
    // 标题是会话级的，不属于某一次 run：它可能在 `chatEnd` 之后才由服务端
    // 起好。所以走 `_acceptStream` 之前就处理，且不带 sequence 也认。
    if (type == 'sessionTitle') {
      final title = event['title'] as String?;
      if (title != null && title.isNotEmpty) runtime.title = title;
      return;
    }
    if (!_acceptStream(runtime, event)) return;
    runtime.lastSequence = (event['sequence'] as num).toInt();
    final assistant = _assistantForRun(runtime, event['runId'] as String?);
    switch (type) {
      case 'chatChunk':
        assistant?.text += event['chunk'] as String? ?? '';
      case 'chatReasoning':
        assistant?.reasoning += event['chunk'] as String? ?? '';
      case 'toolCall':
        assistant?.tools.add(ToolBlock(
          callId: event['callId'] as String? ?? '',
          name: event['name'] as String? ?? '',
          arguments: '${event['input'] ?? ''}',
        ));
      case 'toolResult':
        final callId = event['callId'] as String? ?? '';
        final tools = assistant?.tools ?? const <ToolBlock>[];
        for (final tool in tools.reversed) {
          if (tool.callId != callId) continue;
          tool.result = event['content'] as String? ?? '';
          tool.isError = event['isError'] == true;
          break;
        }
      case 'toolPermissionRequest':
        runtime.pendingPermission = event;
        if (runtime == current) permissionVisible = true;
      case 'personMentionChoice':
        // 只记事件本身：界面拿 candidates 直接渲染。没有 `_acceptStream` 之外的
        // 副作用，因为这一轮回答照常继续。
        runtime.pendingMention = event;
      case 'chatEnd':
        if (event['fullResponse'] is String) {
          assistant?.text = event['fullResponse'] as String;
        }
        runtime.isStreaming = false;
        runtime.awaitingReply = false;
      case 'chatCancelled':
        if (event['fullResponse'] is String) {
          assistant?.text = event['fullResponse'] as String;
        }
        runtime.isStreaming = false;
        runtime.awaitingReply = false;
        runtime.pendingPermission = null;
        if (runtime == current) permissionVisible = false;
    }
  }

  void _applyError(SessionRuntime runtime, Map<String, Object?> event) {
    final sequence = event['sequence'];
    if (sequence == null) {
      runtime.awaitingReply = false;
      runtime.errorMessage = event['message'] as String? ?? '错误';
      return;
    }
    if (!_acceptStream(runtime, event)) return;
    runtime.lastSequence = (sequence as num).toInt();
    runtime.isStreaming = false;
    runtime.awaitingReply = false;
    runtime.errorMessage = event['message'] as String? ?? '错误';
  }

  bool _acceptStream(SessionRuntime runtime, Map<String, Object?> event) {
    if (event['runId'] != runtime.currentRunId) return false;
    final sequence = event['sequence'];
    if (sequence is! num) return false;
    if (sequence.toInt() <= runtime.lastSequence) return false;
    if (!runtime.isStreaming) return false;
    return true;
  }

  /// 发出一轮消息后立刻调：把「正在生成」的落点摆好。
  ///
  /// 服务端的 `chatStart` 要等这一轮真的开始跑才发得回来（中间还有连模型的
  /// 往返）。如果只在收到 `chatStart` 时插气泡，按完发送到那一刻之间界面上
  /// 什么都不动——用户看到的就是「发完没反应」。所以位置由客户端先占住，
  /// `chatStart` 到了再认领这条气泡（见 `_apply` 的 `chatStart` 分支）。
  ///
  /// 返回的 id 留给调用方在失败时把气泡撤掉。
  String? beginTurn(String sessionId) {
    final runtime = runtimeOf(sessionId);
    runtime.awaitingReply = true;
    final id = 'local-reply-${DateTime.now().microsecondsSinceEpoch}';
    runtime.awaitingBubbleId = id;
    runtime.messages.add(DisplayMessage(id: id, role: 'assistant'));
    // 同一会话里如果还留着上一条没被认领的占位，一并清掉，别叠出两条。
    runtime.messages.removeWhere((message) =>
        message.role == 'assistant' &&
        message.id != id &&
        message.id.startsWith('local-reply-') &&
        message.text.isEmpty &&
        message.reasoning.isEmpty &&
        message.tools.isEmpty);
    _emit();
    return id;
  }

  /// 这一轮没发出去（断线、模型不支持图片等）：撤掉占位气泡。
  void abandonTurn(String sessionId) {
    final runtime = runtimeOf(sessionId);
    runtime.awaitingReply = false;
    final id = runtime.awaitingBubbleId;
    runtime.awaitingBubbleId = null;
    if (id != null) {
      runtime.messages.removeWhere((message) => message.id == id);
    }
    _emit();
  }

  /// 认领等待中的那条空助手气泡；没有就返回 null（走原来的新建路径）。
  DisplayMessage? _takeAwaitingBubble(SessionRuntime runtime) {
    final id = runtime.awaitingBubbleId;
    runtime.awaitingReply = false;
    runtime.awaitingBubbleId = null;
    if (id == null) return null;
    for (final message in runtime.messages) {
      if (message.id == id) return message;
    }
    return null;
  }

  DisplayMessage? _assistantForRun(SessionRuntime runtime, String? runId) {    for (final message in runtime.messages.reversed) {
      if (message.role == 'assistant' && message.runId == runId) return message;
    }
    return null;
  }

  void _send(Map<String, Object?> message) {
    outbound.add(message);
    onSend?.call(message);
  }

  void _emit() => onChanged?.call();

  /// 只给测试用：手工触发一次通知。
  ///
  /// 生产路径上每条事件都会走到 [_emit]；测试里想模拟「正文刚进来」却不想
  /// 造一路假的事件流，有这个就不必为了断言去伪造 `runId` / `sequence`。
  @visibleForTesting
  void notifyForTest() => _emit();
}

class SessionRuntime {
  final List<DisplayMessage> messages = [];
  bool isStreaming = false;

  /// 这一轮还没结束（不管是已经开跑，还是刚发出去在等 `chatStart`）。
  /// 「再按一次就是停止」这类判断都该用它，只看 `isStreaming` 会漏掉等待期。
  bool get isBusy => isStreaming || awaitingReply;

  /// 已经发出、但服务端还没回 `chatStart` 的那一小段。
  ///
  /// 这一帧起界面上就该有「正在生成」，否则按完发送到第一个事件之间
  /// 界面上什么都不会动（见 [SessionMachine.beginTurn]）。
  bool awaitingReply = false;

  /// 等待期间那条空的助手气泡的 id；`chatStart` 到了就把它认领成这一次回复。
  String? awaitingBubbleId;

  String? currentRunId;
  int lastSequence = 0;
  final List<Map<String, Object?>> pendingEvents = [];
  Map<String, Object?>? pendingPermission;
  /// 这句话点名了多个人，等人指定一个（plan_people_links §7）。
  ///
  /// 与 [pendingPermission] 分开：那个不答就不执行，这个不答也不影响这一轮回答，
  /// 只是下一轮少一张卡片。所以界面可以放在输入框上方，不抢焦点。
  Map<String, Object?>? pendingMention;
  String? errorMessage;
  String? title;
  String? lastProvider;
  String? lastModel;
  String? lastThinkingEffort;  /// 本会话勾选的领域（plan_experts §4）。名单以服务端为准，界面上不写死。
  List<String>? experts;
  /// 人在候选条上选定的人。下一次发送时随 `chatMessage` 带给服务端，
  /// 之后由服务端记在会话上（plan_people_links §7）。
  String? selectedFocusPersonId;
}
