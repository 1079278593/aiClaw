import 'package:aiclaw_mobile/src/app_controller.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 「拿去问这篇」的上下文链路。
///
/// 曾经的 bug：`_ask` 借道 `openDocumentAt`，那条路走 `/api/documents/content`，
/// 只认 `knowledge_base/` 与 `distill/`。心得文件必然被拒，用户点「拿去问」
/// 只会看到一句「无法附带该心得」。
///
/// 现在改走 `attachReflectionContext`：只填路径与标题，不碰文档预览。
void main() {
  test('attachReflectionContext 认心得路径，并把附带开关打开', () async {
    SharedPreferences.setMockInitialValues({});
    final controller = AppController()
      ..baseUrl = 'http://x'
      ..token = 't';

    expect(controller.attachDocument, isFalse);
    await controller.attachReflectionContext(
      'reflections/认知/认知偏差.md',
      title: '认知偏差',
    );

    expect(controller.openDocument?.path, 'reflections/认知/认知偏差.md');
    expect(controller.openDocument?.title, '认知偏差');
    expect(controller.attachDocument, isTrue, reason: '不打开开关，发送时不会带上 previewPath');
  });

  test('空路径不产生半截上下文', () async {
    SharedPreferences.setMockInitialValues({});
    final controller = AppController()
      ..baseUrl = 'http://x'
      ..token = 't';

    await controller.attachReflectionContext('   ');
    expect(controller.openDocument, isNull);
  });

  test('标题为空时只记路径，不编一个假标题', () async {
    SharedPreferences.setMockInitialValues({});
    final controller = AppController()
      ..baseUrl = 'http://x'
      ..token = 't';

    await controller.attachReflectionContext('reflections/某篇.md');
    expect(controller.openDocument?.path, 'reflections/某篇.md');
    expect(controller.openDocument?.title, isNull);
  });
}
