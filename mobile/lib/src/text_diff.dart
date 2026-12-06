/// 文本改动的**逐行**对比，两端只有这一套算法。
///
/// 起因：改动确认页原来把「现在」和「应用后」并排成两篇文章，靠人用眼睛
/// 逐行对齐。中文一行信息量大、两栏宽度又不一致，实际几乎没法比对——
/// 用户只能通读全文再猜改了哪儿，而这正是「应用」按钮不可撤销时的风险点。
///
/// 做法是标准的 LCS（最长公共子序列）行比对，输出一条**单栏**的行序列：
/// 未变的行原样，改动的行分别标成新增 / 删除。不做词级或字符级的差异——
/// 中文没有空格分词，字符级高亮会在整行几乎全变时变成一片色块，反而更难读。
library;

/// 一行的角色。
enum DiffLineKind {
  /// 两份都有，未改动。
  same,

  /// 只在新版里出现。
  added,

  /// 只在旧版里出现。
  removed,
}

class DiffLine {
  const DiffLine(this.kind, this.text, {this.oldLine, this.newLine});

  final DiffLineKind kind;
  final String text;

  /// 旧文件里的行号（1 起）。新增行为 null。
  final int? oldLine;

  /// 新文件里的行号（1 起）。删除行为 null。
  final int? newLine;

  bool get isChanged => kind != DiffLineKind.same;
}

/// 改动统计，用来决定要不要折叠未变的段落。
class DiffSummary {
  const DiffSummary({required this.added, required this.removed});

  final int added;
  final int removed;

  bool get isEmpty => added == 0 && removed == 0;
}

/// 计算两份文本的行级差异。
///
/// 末尾的空行不算改动：`normalizeContent` 会补齐一个换行，直接把文本 split
/// 会在结尾多出一条空串，于是「只改了一个字」也报出「删除 1 行」。
List<DiffLine> diffLines(String base, String proposed) {
  final a = _split(base);
  final b = _split(proposed);
  final ops = _lcsOps(a, b);
  final out = <DiffLine>[];
  var oldNo = 1;
  var newNo = 1;
  for (final op in ops) {
    switch (op.kind) {
      case DiffLineKind.same:
        out.add(DiffLine(op.kind, op.text, oldLine: oldNo++, newLine: newNo++));
      case DiffLineKind.removed:
        out.add(DiffLine(op.kind, op.text, oldLine: oldNo++));
      case DiffLineKind.added:
        out.add(DiffLine(op.kind, op.text, newLine: newNo++));
    }
  }
  return out;
}

DiffSummary summarizeDiff(List<DiffLine> lines) {
  var added = 0;
  var removed = 0;
  for (final line in lines) {
    if (line.kind == DiffLineKind.added) added += 1;
    if (line.kind == DiffLineKind.removed) removed += 1;
  }
  return DiffSummary(added: added, removed: removed);
}

/// 行边界：`\r\n` 先归一，避免 Windows 上编辑过的文件整篇都算改动。
List<String> _split(String text) {
  final normalized = text.replaceAll('\r\n', '\n').replaceAll('\r', '\n');
  if (normalized.isEmpty) return const [];
  final lines = normalized.split('\n');
  // 只有一个结尾换行时 split 会多出一条空串，它不是一行内容。
  if (lines.length > 1 && lines.last.isEmpty) lines.removeLast();
  return lines;
}

class _Op {
  const _Op(this.kind, this.text);
  final DiffLineKind kind;
  final String text;
}

/// LCS 回溯。行数在几百量级，O(n·m) 的表足够；真遇到大文件时会先被
/// [maxDiffCells] 截断成「整体替换」，界面上仍能看懂，只是不再逐行对齐。
List<_Op> _lcsOps(List<String> a, List<String> b) {
  if (a.isEmpty && b.isEmpty) return const [];
  if (a.isEmpty) return [for (final line in b) _Op(DiffLineKind.added, line)];
  if (b.isEmpty) return [for (final line in a) _Op(DiffLineKind.removed, line)];
  if (a.length * b.length > maxDiffCells) {
    return [
      for (final line in a) _Op(DiffLineKind.removed, line),
      for (final line in b) _Op(DiffLineKind.added, line),
    ];
  }

  final n = a.length;
  final m = b.length;
  // 从后往前填表：`table[i][j]` 是 a[i..]、b[j..] 的 LCS 长度。
  // 用一维滚动数组会丢掉回溯所需的信息，这里直接开 (n+1)×(m+1)。
  final table = List<List<int>>.generate(
    n + 1,
    (_) => List<int>.filled(m + 1, 0),
  );
  for (var i = n - 1; i >= 0; i -= 1) {
    for (var j = m - 1; j >= 0; j -= 1) {
      table[i][j] = a[i] == b[j]
          ? table[i + 1][j + 1] + 1
          : (table[i + 1][j] >= table[i][j + 1] ? table[i + 1][j] : table[i][j + 1]);
    }
  }

  final ops = <_Op>[];
  var i = 0;
  var j = 0;
  while (i < n && j < m) {
    if (a[i] == b[j]) {
      ops.add(_Op(DiffLineKind.same, a[i]));
      i += 1;
      j += 1;
    } else if (table[i + 1][j] >= table[i][j + 1]) {
      ops.add(_Op(DiffLineKind.removed, a[i]));
      i += 1;
    } else {
      ops.add(_Op(DiffLineKind.added, b[j]));
      j += 1;
    }
  }
  while (i < n) {
    ops.add(_Op(DiffLineKind.removed, a[i]));
    i += 1;
  }
  while (j < m) {
    ops.add(_Op(DiffLineKind.added, b[j]));
    j += 1;
  }
  return ops;
}

/// LCS 表的格子上限。超过就退化成「整体替换」，避免一次比对吃掉几十 MB。
const maxDiffCells = 400 * 1000;
