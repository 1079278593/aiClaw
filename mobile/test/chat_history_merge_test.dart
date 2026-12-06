import 'package:aiclaw_mobile/src/chat_models.dart';
import 'package:aiclaw_mobile/ui/chat_cell.dart';
import 'package:flutter_test/flutter_test.dart';

/// 历史里一轮落成多行：`assistant(tool_calls)` → 若干 `tool` 结果 → `assistant(正文)`。
///
/// 生成过程中这三样在**同一条** `DisplayMessage` 上，气泡里的提案动作也挂在那条上。
/// 若重新进入会话时还按原样拆成三条，动作就会跑到正文为空的工具气泡上——
/// 关掉「显示过程」时那条气泡整条不画，动作随之消失。
/// 这组断言盯的就是「读回来的形状必须和生成时一致」。
void main() {
  test('工具调用并入这一轮的回答，提案动作跟着正文走', () {
    final history = parseHistory([
      {'id': 'u1', 'role': 'user', 'content': '帮我把这篇改一下'},
      {
        'id': 'a1',
        'role': 'assistant',
        'content': '',
        'tool_calls': [
          {
            'id': 'c1',
            'function': {'name': 'propose_change', 'arguments': '{"target":"reflections/inbox/甲.md"}'},
          },
        ],
      },
      {
        'id': 't1',
        'role': 'tool',
        'tool_call_id': 'c1',
        'content': '已创建提案 20261206T023512-ab3（update reflections/inbox/甲.md），等待确认',
      },
      {'id': 'a2', 'role': 'assistant', 'content': '改好了，看一下。'},
    ]);

    expect(history, hasLength(2));
    final reply = history.last;
    expect(reply.role, 'assistant');
    expect(reply.text, '改好了，看一下。');
    // 工具与结果都和正文同一条：关掉过程也不影响动作可见。
    expect(reply.tools, hasLength(1));
    expect(reply.tools.single.result, contains('20261206T023512-ab3'));

    final refs = proposalsInMessage(reply);
    expect(refs, hasLength(1));
    expect(refs.single.id, '20261206T023512-ab3');
    expect(refs.single.target, 'reflections/inbox/甲.md');
  });

  test('正文为空的工具行并入本轮的回答，不和下一轮串在一起', () {
    final history = parseHistory([
      {'id': 'u1', 'role': 'user', 'content': '第一轮'},
      {
        'id': 'a1',
        'role': 'assistant',
        'content': '',
        'tool_calls': [
          {'id': 'c1', 'function': {'name': 'read', 'arguments': '{}'}},
        ],
      },
      {'id': 't1', 'role': 'tool', 'tool_call_id': 'c1', 'content': '读到了'},
      {'id': 'a2', 'role': 'assistant', 'content': '第一轮的回答'},
      {'id': 'u2', 'role': 'user', 'content': '第二轮'},
      {'id': 'a3', 'role': 'assistant', 'content': '第二轮的回答'},
    ]);

    expect(history.map((message) => message.text).toList(), [
      '第一轮',
      '第一轮的回答',
      '第二轮',
      '第二轮的回答',
    ]);
    // 工具挂在第一轮那条上，不落到第二轮。
    expect(history[1].tools.single.result, '读到了');
    expect(history[3].tools, isEmpty);
  });

  test('整轮只有工具而没有正文时，工具仍然可见', () {
    final history = parseHistory([
      {'id': 'u1', 'role': 'user', 'content': '记一下'},
      {
        'id': 'a1',
        'role': 'assistant',
        'content': '',
        'tool_calls': [
          {'id': 'c1', 'function': {'name': 'write', 'arguments': '{}'}},
        ],
      },
      {'id': 't1', 'role': 'tool', 'tool_call_id': 'c1', 'content': '已创建提案 x-1（create a.md）'},
      {'id': 'a2', 'role': 'assistant', 'content': ''},
    ]);

    expect(history, hasLength(2));
    final reply = history.last;
    expect(reply.text, isEmpty);
    expect(reply.tools.single.result, contains('x-1'));
  });
}
