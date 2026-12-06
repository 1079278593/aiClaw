import 'package:aiclaw_mobile/src/chat_models.dart';
import 'package:aiclaw_mobile/src/session_machine.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  Map<String, Object?> loaded(String requestId, String sessionId, List<Map<String, Object?>> messages) {
    return {
      'type': 'sessionLoaded',
      'requestId': requestId,
      'session': {'id': sessionId, 'title': sessionId, 'messages': messages},
    };
  }

  test('切换后两边的文本和工具都还在', () {
    final machine = SessionMachine();
    machine.selectSession('A');
    final joinA = machine.sessionLoadRequestId!;
    machine.onServerMessage(loaded(joinA, 'A', []));
    machine.onServerMessage({
      'type': 'chatStart',
      'sessionId': 'A',
      'runId': 'a1',
      'sequence': 1,
    });
    machine.onServerMessage({
      'type': 'chatChunk',
      'sessionId': 'A',
      'runId': 'a1',
      'sequence': 2,
      'chunk': 'Hello',
    });

    machine.selectSession('B');
    machine.onServerMessage({
      'type': 'chatStart',
      'sessionId': 'B',
      'runId': 'b1',
      'sequence': 1,
    });
    machine.onServerMessage({
      'type': 'toolCall',
      'sessionId': 'B',
      'runId': 'b1',
      'sequence': 2,
      'name': 'search',
      'input': {'q': 'x'},
      'callId': 'c1',
    });
    machine.onServerMessage({
      'type': 'toolResult',
      'sessionId': 'B',
      'runId': 'b1',
      'sequence': 3,
      'name': 'search',
      'content': 'found',
      'isError': false,
      'callId': 'c1',
    });
    machine.onServerMessage({
      'type': 'chatChunk',
      'sessionId': 'B',
      'runId': 'b1',
      'sequence': 4,
      'chunk': 'B-text',
    });
    machine.onServerMessage({
      'type': 'chatChunk',
      'sessionId': 'A',
      'runId': 'a1',
      'sequence': 3,
      'chunk': ' world',
    });
    machine.onServerMessage({
      'type': 'chatEnd',
      'sessionId': 'A',
      'runId': 'a1',
      'sequence': 4,
      'fullResponse': 'Hello world',
    });
    machine.onServerMessage({
      'type': 'chatEnd',
      'sessionId': 'B',
      'runId': 'b1',
      'sequence': 5,
      'fullResponse': 'B-text',
    });

    machine.selectSession('A');
    expect(machine.runtimeOf('A').messages.single.text, 'Hello world');
    machine.selectSession('B');
    final b = machine.runtimeOf('B').messages.single;
    expect(b.text, 'B-text');
    expect(b.tools.single.name, 'search');
    expect(b.tools.single.result, 'found');
    machine.selectSession('A');
    expect(machine.runtimeOf('A').messages.single.text, 'Hello world');
  });

  test('后台的工具调用、结果和文本按到达顺序回放', () {
    final machine = SessionMachine();
    machine.selectSession('A');
    machine.selectSession('B');
    machine.onServerMessage({
      'type': 'chatStart',
      'sessionId': 'A',
      'runId': 'a1',
      'sequence': 1,
    });
    machine.onServerMessage({
      'type': 'toolCall',
      'sessionId': 'A',
      'runId': 'a1',
      'sequence': 2,
      'name': 'read',
      'input': {'path': 'a.md'},
      'callId': 't1',
    });
    machine.onServerMessage({
      'type': 'toolResult',
      'sessionId': 'A',
      'runId': 'a1',
      'sequence': 3,
      'name': 'read',
      'content': 'body',
      'isError': false,
      'callId': 't1',
    });
    machine.onServerMessage({
      'type': 'chatChunk',
      'sessionId': 'A',
      'runId': 'a1',
      'sequence': 4,
      'chunk': 'after-tool',
    });

    expect(machine.runtimeOf('A').messages, isEmpty);
    machine.selectSession('A');
    final message = machine.runtimeOf('A').messages.single;
    expect(message.tools.single.name, 'read');
    expect(message.tools.single.result, 'body');
    expect(message.text, 'after-tool');
  });

  test('切走不会自动拒绝权限，切回后仍可确认', () {
    final machine = SessionMachine();
    machine.selectSession('A');
    machine.onServerMessage({
      'type': 'chatStart',
      'sessionId': 'A',
      'runId': 'a1',
      'sequence': 1,
    });
    machine.onServerMessage({
      'type': 'toolPermissionRequest',
      'sessionId': 'A',
      'runId': 'a1',
      'sequence': 2,
      'requestId': 'R1',
      'toolName': 'write',
      'details': {'path': 'a.md'},
    });
    expect(machine.permissionVisible, isTrue);

    final before = machine.outbound.length;
    machine.selectSession('B');
    expect(machine.permissionVisible, isFalse);
    expect(
      machine.outbound.skip(before).any((event) => event['type'] == 'toolPermissionResponse'),
      isFalse,
    );
    expect(machine.runtimeOf('A').pendingPermission?['requestId'], 'R1');

    machine.selectSession('A');
    expect(machine.permissionVisible, isTrue);
    machine.respondPermission(true);
    expect(machine.outbound.last['type'], 'toolPermissionResponse');
    expect(machine.outbound.last['requestId'], 'R1');
    expect(machine.outbound.last['allowed'], isTrue);
    expect(machine.runtimeOf('A').pendingPermission, isNull);
  });

  test('取消后新运行不受旧运行迟到事件影响', () {
    final machine = SessionMachine();
    machine.selectSession('A');
    machine.onServerMessage({
      'type': 'chatStart',
      'sessionId': 'A',
      'runId': 'old',
      'sequence': 1,
    });
    machine.onServerMessage({
      'type': 'chatChunk',
      'sessionId': 'A',
      'runId': 'old',
      'sequence': 2,
      'chunk': 'old',
    });
    machine.cancelCurrent();
    machine.onServerMessage({
      'type': 'chatCancelled',
      'sessionId': 'A',
      'runId': 'old',
      'sequence': 3,
      'fullResponse': 'old',
    });
    machine.onServerMessage({
      'type': 'chatStart',
      'sessionId': 'A',
      'runId': 'new',
      'sequence': 1,
    });
    machine.onServerMessage({
      'type': 'chatChunk',
      'sessionId': 'A',
      'runId': 'old',
      'sequence': 9,
      'chunk': 'LATE',
    });
    machine.onServerMessage({
      'type': 'chatChunk',
      'sessionId': 'A',
      'runId': 'new',
      'sequence': 2,
      'chunk': 'fresh',
    });

    final messages = machine.runtimeOf('A').messages;
    expect(messages, hasLength(2));
    expect(messages.first.text, 'old');
    expect(messages.last.text, 'fresh');
  });

  test('过期的 sessionLoaded 不覆盖最新会话', () {
    final machine = SessionMachine();
    machine.selectSession('A');
    final first = machine.sessionLoadRequestId!;
    machine.onServerMessage(loaded(first, 'A', [
      {'id': '1', 'role': 'user', 'content': 'keep'},
    ]));
    machine.selectSession('B');
    machine.selectSession('A');
    final latest = machine.sessionLoadRequestId!;
    expect(latest, isNot(first));

    machine.onServerMessage(loaded(first, 'A', [
      {'id': '1', 'role': 'user', 'content': 'keep'},
      {'id': '2', 'role': 'user', 'content': 'stale'},
    ]));
    expect(machine.runtimeOf('A').messages.single.text, 'keep');

    machine.onServerMessage(loaded(latest, 'A', [
      {'id': '1', 'role': 'user', 'content': 'keep'},
      {'id': '3', 'role': 'user', 'content': 'fresh'},
    ]));
    expect(machine.runtimeOf('A').messages.map((message) => message.text), ['keep', 'fresh']);
  });

  test('尚未落盘的本地用户消息不会被同一次 join 的快照清掉', () {
    final machine = SessionMachine();
    machine.selectSession('A');
    final requestId = machine.sessionLoadRequestId!;
    machine.onServerMessage(loaded(requestId, 'A', [
      {'id': '1', 'role': 'user', 'content': 'keep'},
    ]));
    machine.runtimeOf('A').messages.add(DisplayMessage(
      id: 'local-1',
      role: 'user',
      text: 'just-sent',
    ));
    machine.onServerMessage(loaded(requestId, 'A', [
      {'id': '1', 'role': 'user', 'content': 'keep'},
    ]));
    expect(
      machine.runtimeOf('A').messages.map((message) => message.text),
      ['keep', 'just-sent'],
    );
  });

  group('重新生成', () {
    /// 一个已经聊过一轮的会话：提问 1 + 回答 1 + 提问 2 + 回答 2。
    SessionMachine answered() {
      final machine = SessionMachine();
      machine.selectSession('A');
      machine.onServerMessage(loaded(machine.sessionLoadRequestId!, 'A', [
        {'id': 'u1', 'role': 'user', 'content': '第一问'},
        {'id': 'a1', 'role': 'assistant', 'content': '第一答'},
        {'id': 'u2', 'role': 'user', 'content': '第二问'},
        {'id': 'a2', 'role': 'assistant', 'content': '第二答'},
      ]));
      return machine;
    }

    test('本地立刻裁掉这条回答，并摆好新的「正在生成」', () {
      final machine = answered();
      expect(machine.current!.messages.map((message) => message.id), ['u1', 'a1', 'u2', 'a2']);

      final ok = machine.regenerate('A', 'a2', {'type': 'regenerateMessage'});
      expect(ok, isTrue);

      // u2 留着（服务端拿它再问一次），a2 已经不在，尾部换成占位气泡。
      final ids = machine.current!.messages.map((message) => message.id).toList();
      expect(ids.take(3), ['u1', 'a1', 'u2']);
      expect(ids.last, startsWith('local-reply-'));
      expect(machine.current!.isBusy, isTrue);
      // 载荷原样发出去，客户端不重发提问内容。
      expect(machine.outbound.last['type'], 'regenerateMessage');
      expect(machine.outbound.last.containsKey('content'), isFalse);
    });

    test('生成中不允许重新生成', () {
      final machine = answered();
      // 先让这一轮真的开跑（`chatStart` 会认领那条占位，运行时进入 streaming）。
      machine.beginTurn('A');
      machine.onServerMessage({
        'type': 'chatStart',
        'sessionId': 'A',
        'runId': 'r9',
        'sequence': 1,
      });
      expect(machine.current!.isBusy, isTrue);
      final before = machine.current!.messages.map((message) => message.id).toList();
      expect(machine.regenerate('A', 'a2', {'type': 'regenerateMessage'}), isFalse);
      // 一条都不能少：被拒绝时不该已经吃掉内容。
      expect(machine.current!.messages.map((message) => message.id), before);
    });

    test('从这条回答起往后全部丢掉（含它自己）', () {
      final machine = answered();
      // 对中间那条也能用，但界面只给最后一条挂按钮——这里的语义是
      // 「删掉这条和它之后」，否则重跑会留下半截对话。
      expect(machine.regenerate('A', 'a1', {'type': 'regenerateMessage'}), isTrue);
      final ids = machine.current!.messages.map((message) => message.id).toList();
      expect(ids.first, 'u1');
      expect(ids, isNot(contains('a1')));
      expect(ids, isNot(contains('u2')));
      expect(ids, isNot(contains('a2')));
      expect(ids.last, startsWith('local-reply-'));
    });

    test('对用户消息点重新生成会被拒，什么都不动', () {
      final machine = answered();
      expect(machine.regenerate('A', 'u2', {'type': 'regenerateMessage'}), isFalse);
      expect(machine.current!.messages.map((message) => message.id), ['u1', 'a1', 'u2', 'a2']);
    });
  });

  group('这句话提到的人（阶段 2）', () {
    Map<String, Object?> mentionChoice(String sessionId, String runId, int sequence) => {
      'type': 'personMentionChoice',
      'sessionId': sessionId,
      'runId': runId,
      'sequence': sequence,
      'labels': ['小雨'],
      'candidates': [
        {'personId': 'p1', 'name': '林雨', 'relation': '同事', 'linkType': '朋友'},
        {'personId': 'p2', 'name': '苏小满', 'relation': '', 'linkType': ''},
      ],
    };

    SessionMachine streaming(String sessionId) {
      final machine = SessionMachine();
      machine.selectSession(sessionId);
      machine.onServerMessage(loaded(machine.sessionLoadRequestId!, sessionId, []));
      machine.onServerMessage({
        'type': 'chatStart',
        'sessionId': sessionId,
        'runId': 'r1',
        'sequence': 1,
      });
      return machine;
    }

    test('收到候选后挂在运行时上，选人后记下并收起提示', () {
      final machine = streaming('A');
      machine.onServerMessage(mentionChoice('A', 'r1', 2));
      expect(machine.current?.pendingMention?['candidates'], hasLength(2));

      machine.chooseMentionPerson('p1');
      expect(machine.current?.pendingMention, isNull);
      // 选择不立即发消息：人可能只是先确认，接着自己写下一句。
      expect(machine.current?.selectedFocusPersonId, 'p1');
      expect(
        machine.outbound.where((message) => message['type'] == 'chatMessage'),
        isEmpty,
      );
    });

    test('选过的 id 会随下一条 chatMessage 一起带出去', () {
      final machine = streaming('A');
      machine.onServerMessage(mentionChoice('A', 'r1', 2));
      machine.chooseMentionPerson('p2');
      final payload = chatMessagePayload(
        sessionId: 'A',
        content: '他说他老婆下周回来',
        provider: 'x',
        model: 'm',
        thinkingEffort: 'off',
        focusPersonId: machine.current?.selectedFocusPersonId,
      );
      expect(payload['focusPersonId'], 'p2');
    });

    test('关掉提示不会记人', () {
      final machine = streaming('A');
      machine.onServerMessage(mentionChoice('A', 'r1', 2));
      machine.dismissMentionChoice();
      expect(machine.current?.pendingMention, isNull);
      expect(machine.current?.selectedFocusPersonId, isNull);
    });

    test('别的会话的候选不会串到当前会话', () {
      final machine = streaming('A');
      machine.onServerMessage(mentionChoice('B', 'r9', 2));
      expect(machine.current?.pendingMention, isNull);
      // 后台会话的候选先排队，切回去才应用（与其它流事件同一套规则）。
      expect(
        machine.runtimeOf('B').pendingEvents.map((event) => event['type']),
        contains('personMentionChoice'),
      );
    });
  });
}
