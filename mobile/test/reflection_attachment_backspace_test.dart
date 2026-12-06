import 'package:aiclaw_mobile/src/api_client.dart';
import 'package:aiclaw_mobile/src/app_controller.dart';
import 'package:aiclaw_mobile/ui/reflection_page.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 一篇「文字 + 图片 + 文字」的正文，够验证「删除键删到附件边界」这一条路。
const _body = '图片前的一段。\n![](./某篇.assets/abc.jpg)\n图片后的一段。';

class _FakeApi extends ApiClient {
  final deleted = <String>[];
  String savedBody = '';

  @override
  Future<Map<String, Object?>> getJson(Uri uri, {String token = ''}) async {
    if (uri.path.endsWith('/api/reflections/content')) {
      return {
        'reflection': {
          'path': 'reflections/inbox/某篇.md',
          'title': '某篇',
          'body': _body,
        },
      };
    }
    return const {};
  }

  @override
  Future<Map<String, Object?>> sendJson(
    String method,
    Uri uri, {
    String token = '',
    Object? body,
  }) async {
    if (method == 'DELETE') {
      deleted.add('$body');
      return const {};
    }
    if (body is Map && body['body'] is String) savedBody = body['body'] as String;
    return {
      'reflection': {
        'path': 'reflections/inbox/某篇.md',
        'title': '某篇',
        'body': body is Map ? body['body'] ?? '' : '',
      },
    };
  }
}

Future<_FakeApi> _pump(WidgetTester tester) async {
  tester.view.physicalSize = const Size(400, 900);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  final api = _FakeApi();
  final controller = AppController(api: api)..baseUrl = 'http://x';
  await tester.pumpWidget(MaterialApp(
    home: ReflectionPage(controller: controller, path: 'reflections/inbox/某篇.md'),
  ));
  await tester.pumpAndSettle();
  return api;
}

/// 图片后面那一段文字（正文最后一段）。
TextEditingController _afterImage(WidgetTester tester) =>
    tester.widgetList<TextField>(find.byType(TextField)).last.controller!;

/// 模拟「光标贴在这段开头，按了一下删除键」：正好把段首的占位字符吃掉。
void _pressBackspaceAtStart(TextEditingController controller) {
  controller.value = TextEditingValue(
    text: controller.text.substring(1),
    selection: const TextSelection.collapsed(offset: 0),
  );
}

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  testWidgets('图片后面那段文字带一个看不见的占位字符，正文本身不写它', (tester) async {
    final api = await _pump(tester);
    final controller = _afterImage(tester);
    expect(controller.text.startsWith('\u200b'), isTrue,
        reason: '紧跟在附件后面的那一段要能接住删除键');

    // 存盘时不能把零宽字符带进正文。
    await tester.pump(const Duration(seconds: 2));
    await tester.pumpAndSettle();
    expect(api.savedBody.contains('\u200b'), isFalse);
  });

  testWidgets('第一次删除只选中图片，第二次才真的删掉', (tester) async {
    final api = await _pump(tester);
    final controller = _afterImage(tester);

    _pressBackspaceAtStart(controller);
    await tester.pump();
    expect(controller.text.startsWith('\u200b'), isTrue, reason: '占位字符要补回来');
    expect(api.deleted, isEmpty, reason: '第一次不该删文件');

    _pressBackspaceAtStart(controller);
    await tester.pumpAndSettle();
    expect(api.deleted, isNotEmpty, reason: '第二次要删掉附件文件');
  });

  testWidgets('删掉图片后键盘不掉，光标回到删除点', (tester) async {
    await _pump(tester);
    final controller = _afterImage(tester);
    // 先进入编辑状态（真实场景里键盘已经在）。
    tester.widgetList<TextField>(find.byType(TextField)).last.focusNode!.requestFocus();
    await tester.pump();

    _pressBackspaceAtStart(controller);
    await tester.pump();
    _pressBackspaceAtStart(controller);
    await tester.pumpAndSettle();

    final focused = tester
        .widgetList<TextField>(find.byType(TextField))
        .where((field) => field.focusNode?.hasFocus ?? false)
        .length;
    expect(focused, 1, reason: '删完之后应该还有一段正文拿着焦点（键盘不掉）');
  });

  testWidgets('光标落在段首时被挪到占位字符后面', (tester) async {
    await _pump(tester);
    final controller = _afterImage(tester);
    controller.selection = const TextSelection.collapsed(offset: 0);
    await tester.pump();

    expect(controller.selection.baseOffset, 1,
        reason: '停在偏移 0 时按删除，iOS 不会给任何事件；挪到 1 才有可删的字符');
  });

  testWidgets('整段清空后，占位字符会补回来', (tester) async {
    await _pump(tester);
    final controller = _afterImage(tester);
    controller.value = const TextEditingValue(
      text: '',
      selection: TextSelection.collapsed(offset: 0),
    );
    await tester.pump();
    expect(controller.text.startsWith('\u200b'), isTrue);
  });

  testWidgets('图片被删掉后，正文里不再有多余的占位字符', (tester) async {
    final api = await _pump(tester);
    final controller = _afterImage(tester);
    _pressBackspaceAtStart(controller);
    await tester.pump();
    _pressBackspaceAtStart(controller);
    await tester.pumpAndSettle();

    expect(api.savedBody.contains('\u200b'), isFalse);
    expect(api.savedBody.contains('aiclaw-image'), isFalse);
    expect(api.savedBody.contains('图片前的一段。'), isTrue);
  });
}
