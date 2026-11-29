import 'package:flutter/material.dart';

import '../src/app_controller.dart';
import 'ai_theme.dart';

class ConnectPage extends StatefulWidget {
  const ConnectPage({super.key, required this.controller, this.initialError});
  final AppController controller;
  final String? initialError;

  @override
  State<ConnectPage> createState() => _ConnectPageState();
}

class _ConnectPageState extends State<ConnectPage> {
  late final TextEditingController _base = TextEditingController(text: widget.controller.baseUrl);
  late final TextEditingController _token = TextEditingController(text: widget.controller.token);
  String? _error;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    _error = widget.initialError;
  }

  @override
  void didUpdateWidget(ConnectPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.initialError != oldWidget.initialError) _error = widget.initialError;
  }

  @override
  void dispose() {
    _base.dispose();
    _token.dispose();
    super.dispose();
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
    });
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Scaffold(
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.fromLTRB(AiSpace.s3, AiSpace.s4, AiSpace.s3, AiSpace.s3),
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
              '填写运行主服务的地址。启用 accessToken 时需要一并填写。',
              style: theme.textTheme.bodySmall?.copyWith(
                color: AiTokens.of(context).muted,
                height: 1.5,
              ),
            ),
            const SizedBox(height: AiSpace.s3),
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
            if (_error != null) ...[
              const SizedBox(height: AiSpace.s2),
              // 错误用一行浅红底说明，不是裸红字（design/04 错误一节）。
              Container(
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
              ),
            ],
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
          ],
        ),
      ),
    );
  }
}
