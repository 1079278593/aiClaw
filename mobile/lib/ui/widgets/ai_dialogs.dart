/// 通用对话框与底部动作单。
///
/// 这些形状以前散在 6 个页面里各写一遍：删除确认框的按钮颜色、
/// 「取消/删除」的措辞、名称输入框的过滤规则其实都一样，但字号、
/// 危险色、是否 autofocus 各有出入。集中到这里后，页面只描述
/// 「问什么、确认后做什么」。
library;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../src/api_client.dart';

/// 把 API 失败告诉用户：401 静默，其余弹一条提示。
///
/// 401 不弹是因为它意味着「令牌失效了」，这一层弹 SnackBar 只会永远闪在
/// 跳回登录页的动画里；真正的提示由连接页负责。以前这个判断在 18 个
/// catch 块里各写一遍，漏掉的地方会出现「提示已过期」的红色浮层
/// 盖在登录页上。
void showApiError(BuildContext context, Object error) {
  if (!context.mounted) return;
  if (error is ApiException && error.unauthorized) return;
  final message = error is ApiException ? error.message : '$error';
  ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(message)));
}

/// 破坏性动作的确认框：标题说明要删什么，正文说明后果。
///
/// 确认按钮用 `colorScheme.error` 上色——这是「不可逆」的唯一视觉信号。
/// 非破坏性动作（轮换令牌之类）用 [confirmAction] 的 `danger: false`。
Future<bool> confirmDestructive(
  BuildContext context, {
  required String title,
  required String message,
  String confirmLabel = '删除',
  String cancelLabel = '取消',
}) async {
  final result = await showDialog<bool>(
    context: context,
    builder: (context) {
      final scheme = Theme.of(context).colorScheme;
      return AlertDialog(
        title: Text(title),
        content: Text(message),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: Text(cancelLabel),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context, true),
            child: Text(confirmLabel, style: TextStyle(color: scheme.error)),
          ),
        ],
      );
    },
  );
  return result == true;
}

/// 普通确认框：没有「删掉就没了」的语义，确认按钮用默认色。
Future<bool> confirmAction(
  BuildContext context, {
  required String title,
  required String message,
  String confirmLabel = '继续',
  String cancelLabel = '取消',
}) async {
  final result = await showDialog<bool>(
    context: context,
    builder: (context) => AlertDialog(
      title: Text(title),
      content: Text(message),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context, false),
          child: Text(cancelLabel),
        ),
        TextButton(
          onPressed: () => Navigator.pop(context, true),
          child: Text(confirmLabel),
        ),
      ],
    ),
  );
  return result == true;
}

/// 强调型确认框：确认是这一屏的主要动作（写入上下文、应用全部提案）。
///
/// 用 `FilledButton` 而不是 `TextButton`，让「会改变 Agent 行为」和
/// 「只是问一句」在视觉上分得开——这两类以前共用同一种描边按钮。
Future<bool> confirmPrimary(
  BuildContext context, {
  required String title,
  required String message,
  required String confirmLabel,
  String cancelLabel = '取消',
}) async {
  final result = await showDialog<bool>(
    context: context,
    builder: (context) => AlertDialog(
      title: Text(title),
      content: Text(message),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context, false),
          child: Text(cancelLabel),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(context, true),
          child: Text(confirmLabel),
        ),
      ],
    ),
  );
  return result == true;
}

/// 单行文本输入框：新建文件夹、重命名人物、改标题都走这个。
///
/// 默认过滤 `/` 与 `\`——这些名字最后都会变成磁盘上的目录名或文件名，
/// 让用户输入路径分隔符只会换来一次 400。需要别的限制时传 [inputFormatters]。
Future<String?> promptText(
  BuildContext context, {
  required String title,
  String label = '名称',
  String initial = '',
  String confirmLabel = '确定',
  List<TextInputFormatter>? inputFormatters,
}) {
  return showDialog<String>(
    context: context,
    builder: (context) => _TextPromptDialog(
      title: title,
      label: label,
      initial: initial,
      confirmLabel: confirmLabel,
      inputFormatters: inputFormatters,
    ),
  );
}

/// 底部动作单的一项。
class AiSheetAction {  const AiSheetAction(this.id, this.label, this.icon, {this.danger = false});

  final String id;
  final String label;
  final IconData icon;
  final bool danger;
}

/// 从底部弹出若干动作，返回选中项的 id；点空白关闭返回 null。
Future<String?> pickSheetAction(
  BuildContext context,
  List<AiSheetAction> actions,
) {
  return showModalBottomSheet<String>(
    context: context,
    builder: (context) {
      final scheme = Theme.of(context).colorScheme;
      return SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            for (final action in actions)
              ListTile(
                leading: Icon(action.icon, color: action.danger ? scheme.error : null),
                title: Text(
                  action.label,
                  style: action.danger ? TextStyle(color: scheme.error) : null,
                ),
                onTap: () => Navigator.pop(context, action.id),
              ),
          ],
        ),
      );
    },
  );
}

class _TextPromptDialog extends StatefulWidget {
  const _TextPromptDialog({
    required this.title,
    required this.label,
    required this.initial,
    required this.confirmLabel,
    this.inputFormatters,
  });

  final String title;
  final String label;
  final String initial;
  final String confirmLabel;
  final List<TextInputFormatter>? inputFormatters;

  @override
  State<_TextPromptDialog> createState() => _TextPromptDialogState();
}

class _TextPromptDialogState extends State<_TextPromptDialog> {
  late final TextEditingController _controller =
      TextEditingController(text: widget.initial);

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text(widget.title),
      content: TextField(
        controller: _controller,
        autofocus: true,
        decoration: InputDecoration(labelText: widget.label),
        inputFormatters: widget.inputFormatters ??
            [FilteringTextInputFormatter.deny(RegExp(r'[/\\]'))],
        onSubmitted: (value) => Navigator.pop(context, value.trim()),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('取消'),
        ),
        TextButton(
          onPressed: () => Navigator.pop(context, _controller.text.trim()),
          child: Text(widget.confirmLabel),
        ),
      ],
    );
  }
}
