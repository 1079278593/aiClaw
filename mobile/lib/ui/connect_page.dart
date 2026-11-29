import 'package:flutter/material.dart';

import '../src/app_controller.dart';
import '../src/saved_account.dart';
import 'ai_theme.dart';

/// 连接页：先是账户列表，再是「新账号」表单。
///
/// 之前每次冷启动都停在这里重填地址和 token。登录过的组合现在存成一条，
/// 点一下就切过去；真要连一台新服务器才展开表单。
class ConnectPage extends StatefulWidget {
  const ConnectPage({super.key, required this.controller, this.initialError});
  final AppController controller;
  final String? initialError;

  @override
  State<ConnectPage> createState() => _ConnectPageState();
}

class _ConnectPageState extends State<ConnectPage> {
  late final TextEditingController _base =
      TextEditingController(text: widget.controller.baseUrl);
  late final TextEditingController _token =
      TextEditingController(text: widget.controller.token);

  /// 表单态。有账号时默认看列表，只有点「添加账号」/ 某条缺 token 才展开。
  late bool _editing = widget.controller.accounts.isEmpty;
  String? _error;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    _error = widget.initialError;
    widget.controller.addListener(_onControllerChanged);
  }

  @override
  void didUpdateWidget(ConnectPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.initialError != oldWidget.initialError) _error = widget.initialError;
  }

  @override
  void dispose() {
    widget.controller.removeListener(_onControllerChanged);
    _base.dispose();
    _token.dispose();
    super.dispose();
  }

  /// 自动重连失败时 `connectError` 由控制器写入，这里同步到页面上的错误条。
  void _onControllerChanged() {
    if (!mounted) return;
    final next = widget.controller.connectError;
    if (next != null && next != _error) setState(() => _error = next);
  }

  Future<void> _submit() async {
    setState(() {
      _busy = true;
      _error = null;
    });
    final error = await widget.controller.signIn(_base.text, _token.text);
    if (!mounted) return;
    setState(() {
      _busy = false;
      _error = error;
      // 连接成功后这一页马上会被整页替换掉；连不上才回到列表，
      // 让用户能换一个账号或改 token，而不是又对着空表单。
      if (error != null && widget.controller.accounts.isNotEmpty) _editing = true;
    });
  }

  Future<void> _connectSaved(SavedAccount account) async {
    if (!account.hasToken) {
      _openForm(account);
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    final error = await widget.controller.signInAccount(account);
    if (!mounted) return;
    setState(() {
      _busy = false;
      _error = error;
    });
    if (error != null) _openForm(account);
  }

  void _openForm(SavedAccount? account) {
    setState(() {
      _editing = true;
      _busy = false;
      _base.text = account?.baseUrl ?? _base.text;
      _token.text = account?.token ?? '';
    });
  }

  Future<void> _forget(SavedAccount account) async {
    final label = account.label;
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text('移除「$label」？'),
        content: const Text('只删掉这台设备上保存的地址与令牌，服务器上的数据不受影响。'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('取消')),
          TextButton(
            onPressed: () => Navigator.pop(context, true),
            child: Text('移除', style: TextStyle(color: Theme.of(context).colorScheme.error)),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    await widget.controller.removeAccount(account);
    if (!mounted) return;
    if (widget.controller.accounts.isEmpty) setState(() => _editing = true);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Scaffold(
      body: SafeArea(
        child: ListenableBuilder(
          listenable: widget.controller,
          builder: (context, _) => ListView(
            padding: const EdgeInsets.fromLTRB(AiSpace.s3, AiSpace.s4, AiSpace.s3, AiSpace.s3),
            children: [
              _header(theme),
              const SizedBox(height: AiSpace.s3),
              if (_error != null) ...[_errorBanner(theme), const SizedBox(height: AiSpace.s2)],
              if (_busy) ...[
                const LinearProgressIndicator(minHeight: 2),
                const SizedBox(height: AiSpace.s2),
              ],
              if (_editing)
                _form(theme)
              else ...[
                _accountList(theme),
                const SizedBox(height: AiSpace.s2),
                TextButton.icon(
                  onPressed: () => _openForm(null),
                  icon: const Icon(Icons.add, size: 18),
                  label: const Text('添加账号'),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }

  Widget _header(ThemeData theme) {
    final scheme = theme.colorScheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        // 首屏是「还没连上」：给一个图标把这一屏从纯文字里拉出来，
        // 不要让人对着一行标题填表。
        Container(
          width: 52,
          height: 52,
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: scheme.primaryContainer,
            borderRadius: BorderRadius.circular(AiRadius.card),
          ),
          child: Icon(Icons.hub_outlined, size: 26, color: scheme.onPrimaryContainer),
        ),
        const SizedBox(height: AiSpace.s3),
        Text(
          '连接 aiClaw',
          style: theme.textTheme.headlineSmall?.copyWith(
            fontWeight: FontWeight.w600,
            color: scheme.onSurface,
          ),
        ),
        const SizedBox(height: AiSpace.s1),
        Text(
          '选一个连接过的账号，或添加一台新服务器。启用 accessToken 时需要一并填写。',
          style: theme.textTheme.bodySmall?.copyWith(
            color: AiTokens.of(context).muted,
            height: 1.5,
          ),
        ),
      ],
    );
  }

  Widget _errorBanner(ThemeData theme) {
    final scheme = theme.colorScheme;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: scheme.errorContainer,
        borderRadius: BorderRadius.circular(AiRadius.small),
      ),
      child: Row(
        children: [
          Icon(Icons.error_outline, size: 18, color: scheme.onErrorContainer),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              _error!,
              style: theme.textTheme.bodySmall?.copyWith(
                color: scheme.onErrorContainer,
                height: 1.4,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _accountList(ThemeData theme) {
    final accounts = widget.controller.accounts;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(4, 0, 4, AiSpace.s1),
          child: Text(
            '账号',
            style: theme.textTheme.labelMedium?.copyWith(
              color: AiTokens.of(context).muted,
              letterSpacing: 0.4,
            ),
          ),
        ),
        for (var i = 0; i < accounts.length; i += 1) ...[
          if (i > 0) const SizedBox(height: AiCardRow.gap),
          _accountCard(accounts[i]),
        ],
      ],
    );
  }

  Widget _accountCard(SavedAccount account) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final tokens = AiTokens.of(context);
    final current = account.baseUrl == widget.controller.baseUrl &&
        (account.accountId.isEmpty || account.accountId == widget.controller.config?.accountId);
    return Material(
      color: scheme.surfaceContainerLow,
      borderRadius: BorderRadius.circular(AiRadius.card),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: _busy ? null : () => _connectSaved(account),
        child: AiCardRow.frame(
          child: Row(
            children: [
              Container(
                width: 32,
                height: 32,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: scheme.primaryContainer,
                  borderRadius: BorderRadius.circular(AiRadius.small),
                ),
                child: Text(
                  account.label.isEmpty ? '?' : account.label.substring(0, 1).toUpperCase(),
                  style: theme.textTheme.titleSmall?.copyWith(
                    color: scheme.onPrimaryContainer,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Row(
                      children: [
                        Flexible(
                          child: Text(
                            account.label,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: theme.textTheme.bodyMedium?.copyWith(
                              fontWeight: FontWeight.w600,
                              color: scheme.onSurface,
                            ),
                          ),
                        ),
                        if (current) ...[
                          const SizedBox(width: 8),
                          Text(
                            '上次使用',
                            style: theme.textTheme.labelSmall?.copyWith(color: tokens.muted),
                          ),
                        ],
                        if (!account.hasToken) ...[
                          const SizedBox(width: 8),
                          Text(
                            '缺少令牌',
                            style: theme.textTheme.labelSmall?.copyWith(color: scheme.error),
                          ),
                        ],
                      ],
                    ),
                    const SizedBox(height: 2),
                    Text(
                      account.detail,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.labelSmall?.copyWith(color: tokens.muted),
                    ),
                  ],
                ),
              ),
              // 收缩菜单的热区：默认 48 的触摸区会把这张两行卡片撑高，
              // 和别的列表卡片不是同一高度。`constraints` 是**弹出菜单**的
              // 约束，不能拿来缩按钮，所以只调 padding 与 iconSize。
              PopupMenuButton<String>(
                tooltip: '账号操作',
                iconSize: 18,
                iconColor: tokens.muted,
                padding: EdgeInsets.zero,
                splashRadius: 14,
                onSelected: (value) {
                  if (value == 'edit') _openForm(account);
                  if (value == 'forget') _forget(account);
                },
                itemBuilder: (context) => const [
                  PopupMenuItem(value: 'edit', child: Text('重新填写令牌')),
                  PopupMenuItem(value: 'forget', child: Text('移除记录')),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _form(ThemeData theme) {
    final hasAccounts = widget.controller.accounts.isNotEmpty;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (hasAccounts)
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton.icon(
              onPressed: _busy ? null : () => setState(() => _editing = false),
              icon: const Icon(Icons.arrow_back, size: 18),
              label: const Text('账号列表'),
            ),
          ),
        TextField(
          controller: _base,
          keyboardType: TextInputType.url,
          decoration: const InputDecoration(
            labelText: '服务器地址',
            hintText: 'http://192.168.1.10:3000',
          ),
        ),
        const SizedBox(height: AiSpace.s2),
        TextField(
          controller: _token,
          obscureText: true,
          decoration: const InputDecoration(labelText: 'access token'),
          onSubmitted: (_) => _submit(),
        ),
        const SizedBox(height: AiSpace.s3),
        FilledButton(
          onPressed: _busy ? null : _submit,
          child: _busy
              ? const SizedBox(
                  width: 16,
                  height: 16,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : const Text('连接'),
        ),
        const SizedBox(height: AiSpace.s1),
        Text(
          '连接成功后会记进账号列表，下次点一下就能回来。',
          style: theme.textTheme.labelSmall?.copyWith(color: AiTokens.of(context).muted),
        ),
      ],
    );
  }
}
