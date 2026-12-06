import 'package:aiclaw_mobile/src/text_diff.dart';
import 'package:flutter_test/flutter_test.dart';

/// diff 算法本身的断言。渲染层另有 `ai_diff_view_test.dart`。
void main() {
  group('行级 diff', () {
    test('完全相同时全是 same，没有增删', () {
      final lines = diffLines('甲\n乙\n丙\n', '甲\n乙\n丙\n');
      expect(lines.every((l) => l.kind == DiffLineKind.same), isTrue);
      expect(summarizeDiff(lines).isEmpty, isTrue);
    });

    test('改一行只报这一行增删，其余保持不变', () {
      final lines = diffLines('甲\n乙\n丙\n', '甲\n乙改\n丙\n');
      final summary = summarizeDiff(lines);
      expect(summary.added, 1);
      expect(summary.removed, 1);
      // 未改的两行仍是 same，不会被顺带标成改动。
      expect(lines.where((l) => l.kind == DiffLineKind.same).length, 2);
    });

    test('新增一行', () {
      final lines = diffLines('甲\n丙\n', '甲\n乙\n丙\n');
      expect(summarizeDiff(lines).added, 1);
      expect(summarizeDiff(lines).removed, 0);
      final added = lines.firstWhere((l) => l.kind == DiffLineKind.added);
      expect(added.text, '乙');
      expect(added.oldLine, isNull, reason: '新增的行没有旧行号');
      expect(added.newLine, 2);
    });

    test('删除一行', () {
      final lines = diffLines('甲\n乙\n丙\n', '甲\n丙\n');
      expect(summarizeDiff(lines).removed, 1);
      expect(summarizeDiff(lines).added, 0);
      final removed = lines.firstWhere((l) => l.kind == DiffLineKind.removed);
      expect(removed.text, '乙');
      expect(removed.newLine, isNull, reason: '删掉的行没有新行号');
      expect(removed.oldLine, 2);
    });

    test('末尾换行不算一次改动', () {
      // 服务端会补齐单个结尾换行；不能因为这个报出「删除 1 行」。
      final lines = diffLines('甲\n乙\n', '甲\n乙');
      expect(summarizeDiff(lines).isEmpty, isTrue);
    });

    test('CRLF 与 LF 不产生整篇改动', () {
      final lines = diffLines('甲\r\n乙\r\n', '甲\n乙\n');
      expect(summarizeDiff(lines).isEmpty, isTrue);
    });

    test('新建文件：旧内容为空时全是新增', () {
      final lines = diffLines('', '第一行\n第二行\n');
      expect(summarizeDiff(lines).added, 2);
      expect(summarizeDiff(lines).removed, 0);
      expect(lines.every((l) => l.kind == DiffLineKind.added), isTrue);
    });

    test('旧内容为空串且新内容也为空：没有任何行', () {
      expect(diffLines('', ''), isEmpty);
    });

    test('行号连续：same 同时有新旧行号', () {
      final lines = diffLines('甲\n乙\n丙\n', '甲\n丙\n');
      final same = lines.firstWhere((l) => l.kind == DiffLineKind.same);
      expect(same.oldLine, 1);
      expect(same.newLine, 1);
      // 丙 在旧文件是第 3 行、新文件是第 2 行。
      final last = lines.last;
      expect(last.text, '丙');
      expect(last.oldLine, 3);
      expect(last.newLine, 2);
    });

    test('行数超过上限时退化成整体替换，仍能区分增删', () {
      final base = List.generate(700, (i) => '旧 $i').join('\n');
      final next = List.generate(700, (i) => '新 $i').join('\n');
      final lines = diffLines(base, next);
      expect(summarizeDiff(lines).removed, 700);
      expect(summarizeDiff(lines).added, 700);
    });
  });
}
