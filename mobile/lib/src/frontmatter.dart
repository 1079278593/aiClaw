/// Markdown 文件里的 YAML 版本头处理。
///
/// `people/<id>/digest.md`、`current.md`、`profile.md` 开头都有一段
/// `---\n schemaVersion: 1 \n---`，它是给以后迁移格式用的标记，不是内容。
/// 以前几处直接把整份文件当正文渲染 / 当提示词材料，于是界面上出现
/// 「一条分割线 + 一行 schemaVersion: 1」，模型也会照着抄进下一条回复。
library;

final _frontmatter = RegExp(r'^\uFEFF?---\r?\n[\s\S]*?\r?\n---\r?\n?');

/// 去掉开头的 YAML 块。正文中间的 `---`（真正的分割线）不动。
String stripFrontmatter(String markdown) => markdown.replaceFirst(_frontmatter, '').trim();

/// 保护性清洗：只保留看起来像内容的行。
///
/// 旧数据里模型抄回来的版本头已经混进了正文中间（不在开头），上面那个
/// 正则抓不到。这里按行剔除，覆盖三种抄法：单独一行的 `---`、`schemaVersion: N`、
/// 以及紧跟其后的空行。
///
/// **只在「这一行确实是版本头」时才动手**：`---` 要连续出现在 `schemaVersion`
/// 的上下一行，避免误删用户自己写的分割线。
String stripVersionHeaderNoise(String markdown) {
  final lines = stripFrontmatter(markdown).split('\n');
  final kept = <String>[];
  for (var i = 0; i < lines.length; i += 1) {
    final line = lines[i].trim();
    if (RegExp(r'^schemaVersion\s*:\s*\d+$').hasMatch(line)) {
      // 上下一对 `---` 也一起清掉。
      if (kept.isNotEmpty && kept.last.trim() == '---') kept.removeLast();
      if (i + 1 < lines.length && lines[i + 1].trim() == '---') i += 1;
      continue;
    }
    kept.add(lines[i]);
  }
  // 清掉一段之后可能留下两三个连续空行，压回一个：段间一个空行本来就是
  // 「一次整理」的边界，多了只是视觉噪声。
  final text = kept.join('\n').replaceAll(RegExp(r'\n{3,}'), '\n\n');
  return text.trim();
}
