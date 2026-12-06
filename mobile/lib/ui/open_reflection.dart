/// 「看这篇」：把一条提案的 target 打开成心得详情页。
///
/// 单独成一个文件，是为了避免 `reflection_page` 与 `reflections_chat_sheet`
/// 互相 import——前者要打开对话，后者要打开文章，写在一个文件里就绕不开。
library;

import 'package:flutter/material.dart';

import '../src/app_controller.dart';
import 'reflection_page.dart';

/// 打开一条提案指向的那篇文章。///
/// 提案的 `target` 是知识区相对路径（`reflections/认知/某篇.md`）。这里统一
/// 去掉 `reflections/` 前缀后交给 [ReflectionPage]——它要的是相对心得根的路径。
///
/// 为什么要走这条：应用之后最自然的下一步是看一眼结果。没有这一步，用户只能
/// 退出对话 → 回心得列表 → 逐层点进文件夹 → 找到那一篇，而路径明明已经在手上。
Future<void> openReflectionTarget(
  BuildContext context,
  AppController controller,
  String target,
) async {
  var path = target.trim();
  if (path.isEmpty) return;
  if (path.startsWith('reflections/')) {
    path = path.substring('reflections/'.length);
  } else if (path.startsWith('knowledge_base/')) {
    // 知识库的文档不属于心得，交给心得详情页只会落到「文件不存在」。
    // 明确说出来，比默默打开一个空页面好。
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('这篇在知识库里，请到「文档」页查看')),
    );
    return;
  }
  if (!context.mounted) return;
  await Navigator.of(context).push(
    MaterialPageRoute<void>(
      builder: (_) => ReflectionPage(controller: controller, path: path),
    ),
  );
}
