import 'package:aiclaw_mobile/src/api_client.dart';
import 'package:aiclaw_mobile/ui/widgets/ai_dialogs.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

/// 这些用例锁的是「对话框与报错的统一约定」：
/// 401 不弹提示、危险动作才用红色、名称输入框过滤路径分隔符。
/// 以前这几条规则散在 12 个文件的 catch 块里，各写各的。

Widget _host(Widget child) => MaterialApp(
      home: Scaffold(body: Builder(builder: (context) => child)),
    );

void main() {
  group('showApiError', () {
    testWidgets('401 静默：跳登录页时不闪提示', (tester) async {
      late BuildContext ctx;
      await tester.pumpWidget(_host(Builder(builder: (context) {
        ctx = context;
        return const SizedBox();
      })));
      showApiError(ctx, ApiException(401, '凭证无效'));
      await tester.pump();
      expect(find.byType(SnackBar), findsNothing);
    });

    testWidgets('其他状态码弹一条带原文的提示', (tester) async {
      late BuildContext ctx;
      await tester.pumpWidget(_host(Builder(builder: (context) {
        ctx = context;
        return const SizedBox();
      })));
      showApiError(ctx, ApiException(409, '原文已被改动'));
      await tester.pump();
      expect(find.text('原文已被改动'), findsOneWidget);
    });
  });

  group('confirmDestructive', () {
    testWidgets('确认按钮是危险色，取消返回 false', (tester) async {
      late BuildContext ctx;
      await tester.pumpWidget(_host(Builder(builder: (context) {
        ctx = context;
        return const SizedBox();
      })));

      final future = confirmDestructive(
        ctx,
        title: '删除「阿宁」？',
        message: '不能恢复。',
      );
      await tester.pumpAndSettle();

      final confirm = tester.widget<TextButton>(
        find.widgetWithText(TextButton, '删除'),
      );
      expect(confirm.child, isA<Text>());
      final style = (confirm.child as Text).style;
      final scheme = Theme.of(tester.element(find.byType(AlertDialog))).colorScheme;
      expect(style?.color, scheme.error);

      await tester.tap(find.text('取消'));
      await tester.pumpAndSettle();
      expect(await future, isFalse);
    });
  });

  group('promptText', () {
    testWidgets('过滤 / 和 \\，避免把路径写进文件名', (tester) async {
      late BuildContext ctx;
      await tester.pumpWidget(_host(Builder(builder: (context) {
        ctx = context;
        return const SizedBox();
      })));

      final future = promptText(ctx, title: '新建文件夹');
      await tester.pumpAndSettle();

      await tester.enterText(find.byType(TextField), 'a/b\\c');
      await tester.tap(find.text('确定'));
      await tester.pumpAndSettle();

      expect(await future, 'abc');
    });
  });
}
