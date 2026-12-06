import 'package:flutter/material.dart';

import '../src/api_client.dart';
import '../src/app_controller.dart';
import 'ai_theme.dart';
import 'widgets/ai_dialogs.dart';
import 'widgets/ai_states.dart';

class AccountSettingsPage extends StatefulWidget {
  const AccountSettingsPage({super.key, required this.controller});
  final AppController controller;

  @override
  State<AccountSettingsPage> createState() => _AccountSettingsPageState();
}

class _ProviderRow {
  _ProviderRow({required this.id, required this.label, required this.configured, required this.models});
  final String id;
  final String label;
  final bool configured;
  final List<({String id, String label})> models;
}

class _AccountSettingsPageState extends State<AccountSettingsPage> {
  final _secrets = <String, TextEditingController>{};
  final _cleared = <String>{};
  final _triliumUrl = TextEditingController();
  /// 单轮工具调用上限。以文字编辑，空串表示沿用服务端值。
  final _maxToolCalls = TextEditingController();
  List<_ProviderRow> _providers = [];
  String _provider = '';
  String _model = '';
  String _accountId = '';
  var _triliumConfigured = false;
  /// 载入时的 Trilium 地址。地址框和密钥框不同：它一进来就有值，
  /// 所以要拿「当前值 != 载入值」判断有没有改，不能按「非空」判断。
  var _triliumUrlAtLoad = '';
  /// 载入时的工具调用上限，用来判断有没有改过。和地址框同理。
  var _maxToolCallsAtLoad = '';
  var _tavilyConfigured = false;
  String? _error;
  var _loading = true;
  var _saving = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    for (final controller in _secrets.values) {
      controller.dispose();
    }
    _triliumUrl.dispose();
    super.dispose();
  }

  TextEditingController _secret(String id) {
    return _secrets.putIfAbsent(id, TextEditingController.new);
  }

  Future<void> _load() async {
    final controller = widget.controller;
    try {
      final data = await controller.api.getJson(
        apiUri(controller.baseUrl, '/api/settings/account'),
        token: controller.token,
      );
      if (!mounted) return;
      setState(() {
        _applyView(data, resetInputs: true);
        _loading = false;
      });
    } on ApiException catch (error) {
      if (!mounted) return;
      setState(() {
        _error = error.unauthorized ? '凭证无效' : error.message;
        _loading = false;
      });
    }
  }

  /// 把 `/api/settings/account` 的那份视图（GET 和 PUT 的返回是同一个形状）
  /// 写进页面状态。
  ///
  /// [resetInputs] 为 true 时把 Trilium 地址也刷成服务端那份（首次加载）；
  /// 为 false 时只更新「已填写 / 未填写」这类派生状态，不碰用户正在编辑的文字。
  void _applyView(Map<String, Object?> data, {required bool resetInputs}) {
    final providers = <_ProviderRow>[];
    final raw = data['providers'];
    if (raw is List) {
      for (final item in raw) {
        if (item is! Map) continue;
        final models = <({String id, String label})>[];
        final rawModels = item['models'];
        if (rawModels is List) {
          for (final model in rawModels) {
            if (model is! Map) continue;
            models.add((id: '${model['id'] ?? ''}', label: '${model['label'] ?? model['id'] ?? ''}'));
          }
        }
        providers.add(_ProviderRow(
          id: '${item['id'] ?? ''}',
          label: '${item['label'] ?? item['id'] ?? ''}',
          configured: item['configured'] == true,
          models: models,
        ));
      }
    }
    _providers = providers;
    _provider = '${data['defaultProvider'] ?? _provider}';
    _model = '${data['defaultModel'] ?? _model}';
    _accountId = '${data['accountId'] ?? widget.controller.config?.accountId ?? ''}';
    final trilium = data['trilium'];
    if (trilium is Map) {
      if (resetInputs) {
        _triliumUrl.text = '${trilium['baseUrl'] ?? ''}';
        _triliumUrlAtLoad = _triliumUrl.text.trim();
      }
      _triliumConfigured = trilium['configured'] == true;
    }
    final tavily = data['tavily'];
    if (tavily is Map) _tavilyConfigured = tavily['configured'] == true;
    final maxToolCalls = data['maxToolCalls'];
    if (maxToolCalls is num) {
      final text = '${maxToolCalls.toInt()}';
      // 不覆盖用户正在输入的内容：只在服务端值和框里不一样时同步。
      if (_maxToolCalls.text != text) _maxToolCalls.text = text;
      _maxToolCallsAtLoad = text;
    }
  }

  _ProviderRow? get _selected {
    for (final provider in _providers) {
      if (provider.id == _provider) return provider;
    }
    return _providers.isEmpty ? null : _providers.first;
  }

  String _statusLabel(String name, String key, bool configured) {
    final filled = configured && !_cleared.contains(key);
    return '$name（${filled ? '已填写' : '未填写'}）';
  }

  /// 单轮工具调用上限。空表示不修改（沿用服务端现值）。
  int? _maxToolCallsValue() {
    final text = _maxToolCalls.text.trim();
    if (text.isEmpty) return null;
    return int.tryParse(text);
  }

  Map<String, Object?> _body() {
    final providers = <String, Object?>{};
    for (final provider in _providers) {
      final value = _secretValue(provider.id);
      if (value != null) providers[provider.id] = {'apiKey': value};
    }
    final trilium = <String, Object?>{'baseUrl': _triliumUrl.text.trim()};
    final token = _secretValue('trilium');
    if (token != null) trilium['token'] = token;
    final body = <String, Object?>{
      'defaultProvider': _provider,
      'defaultModel': _model,
      'providers': providers,
      'trilium': trilium,
    };
    final maxToolCalls = _maxToolCallsValue();
    if (maxToolCalls != null) body['maxToolCalls'] = maxToolCalls;
    final tavily = _secretValue('tavily');
    if (tavily != null) body['tavily'] = {'apiKey': tavily};
    return body;
  }

  String? _secretValue(String key) {
    if (_cleared.contains(key)) return '';
    final value = _secrets[key]?.text.trim() ?? '';
    return value.isEmpty ? null : value;
  }

  Future<void> _save() async {
    if (_saving) return;
    setState(() {
      _saving = true;
      _error = null;
    });
    final controller = widget.controller;
    try {
      final data = await controller.api.sendJson(
        'PUT',
        apiUri(controller.baseUrl, '/api/settings/account'),
        token: controller.token,
        body: _body(),
      );
      if (!mounted) return;
      // 先用**服务端刚返回的那份视图**落地状态，再做后面那些可选的刷新。
      //
      // 之前的顺序是「先 `refreshAfterAccountChange()`，再清输入框」，而那个
      // 调用要重新拉 `/api/config` 并重连 WebSocket。它一旦慢或者挂住，
      // 后面的状态更新就执行不到：密钥其实已经写进去了，界面却还停在
      // 「正在保存」和进页面时那份 `configured` 上，所以第一次保存成功仍然
      // 写着「未填写」，必须退出重进才变——用户会以为压根没存上。
      // PUT 的返回和 GET 是同一个形状，直接套 `_applyView` 即可，不必再打接口。
      setState(() => _applyView(data, resetInputs: false));
      // 已提交的密钥从输入框清掉，避免明文一直挂在屏幕上。
      _refreshAfterSave();
    } on ApiException catch (error) {
      if (!mounted) return;
      setState(() => _error = error.message);
    } finally {
      if (mounted) setState(() => _saving = false);
    }
    if (!mounted) return;
    // 服务商列表、默认模型这些可能因为这次保存而变化，刷新一次。
    // 它是**附加动作**：失败不该把「已经保存成功」的状态推翻，所以放在
    // 最后、吞掉异常，只在真的出错时把底部提示换成一句可重试的说明。
    try {
      await controller.refreshAfterAccountChange();
    } on ApiException {
      // 配置没刷新成功不影响密钥已经写盘，下次进页面会重新读。
    }
  }

  Future<void> _rotateToken() async {
    final confirmed = await confirmAction(
      context,
      title: '轮换访问令牌',
      message: '旧令牌会立即失效。其他设备需要改用新令牌。',
    );
    if (!confirmed || !mounted) return;
    setState(() {
      _saving = true;
      _error = null;
    });
    final controller = widget.controller;
    try {
      final data = await controller.api.sendJson(
        'POST',
        apiUri(controller.baseUrl, '/api/account/token/rotate'),
        token: controller.token,
        body: {},
      );
      final next = data['token'];
      if (next is! String || next.isEmpty) throw ApiException(500, '没有返回新令牌');
      await controller.adoptAccessToken(next);
      if (!mounted) return;
      await showDialog<void>(
        context: context,
        builder: (context) => AlertDialog(
          title: const Text('新访问令牌'),
          content: SelectableText(next),
          actions: [
            TextButton(onPressed: () => Navigator.pop(context), child: const Text('我已复制')),
          ],
        ),
      );
    } on ApiException catch (error) {
      if (!mounted) return;
      setState(() => _error = error.message);
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  void _refreshAfterSave() {
    // 保存成功：把已提交的密钥从输入框里清掉，避免明文一直挂在屏幕上。
    for (final controller in _secrets.values) {
      controller.clear();
    }
    _cleared.clear();
    _triliumUrlAtLoad = _triliumUrl.text.trim();
    _maxToolCallsAtLoad = _maxToolCalls.text.trim();
    setState(() {
      _error = null;
      _savedAt = DateTime.now();
    });
  }

  /// 上次保存成功的时间，用来在底部条上给一句「已保存」。
  DateTime? _savedAt;

  /// 有没有未提交的改动。用来决定底部保存按钮是否可点。
  ///
  /// 密钥输入框里**留空表示不修改**，所以不能一概按「有字就算改」判断：
  /// 只有真的敲了内容、或点了清除（`_cleared` 里有），才算改动。
  bool get _dirty {
    if (_cleared.isNotEmpty) return true;
    for (final entry in _secrets.entries) {
      if (entry.value.text.trim().isNotEmpty) return true;
    }
    if (_triliumUrl.text.trim() != _triliumUrlAtLoad) return true;
    return _maxToolCalls.text.trim() != _maxToolCallsAtLoad;
  }

  String get _saveLabel {
    if (_saving) return '正在保存';
    if (_error != null) return '重试';
    return '保存';
  }

  /// 底部条左侧那行状态说明。
  String get _barHint {
    if (_error != null) return '有内容没能保存';
    if (_dirty) return '有未保存的改动';
    if (_savedAt != null) return '已保存';
    return '改动只保存到当前账号';
  }

  /// 底部固定条：错误就在按钮上方，改动状态就在文案里。
  ///
  /// 不再把错误塞进列表正文——那会产生「错误在屏幕外、按钮却在屏幕内」的错位。
  Widget _saveBar() {
    final theme = Theme.of(context);
    return Material(
      color: theme.colorScheme.surfaceContainerLow,
      child: SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(AiSpace.s2, AiSpace.s1, AiSpace.s2, AiSpace.s1),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (_error != null) ...[
                _ErrorLine(_error!),
                const SizedBox(height: AiSpace.s1),
              ],
              Row(
                children: [
                  Expanded(
                    child: Text(
                      _barHint,
                      style: theme.textTheme.labelSmall?.copyWith(
                        color: _error != null
                            ? theme.colorScheme.error
                            : _dirty
                                ? theme.colorScheme.primary
                                : AiTokens.of(context).muted,
                      ),
                    ),
                  ),
                  const SizedBox(width: AiSpace.s1),
                  FilledButton(
                    // 没有改动就禁用：避免空提交（服务端也把空更新当 bug）。
                    onPressed: (!_dirty || _saving) ? null : _save,
                    child: Text(_saveLabel),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final selected = _selected;
    return Scaffold(      appBar: AppBar(
        toolbarHeight: 48,
        title: Text(_accountId.isEmpty ? '服务与模型' : '服务与模型 · $_accountId'),
      ),
      // 保存固定在底部：这个页面有七八个输入框，往下翻到「令牌」那段时
      // 原来的保存按钮已经滚出屏幕，用户得先滚回去才能提交。
      // 底部条同时承担「有没有未保存改动」的提示。
      bottomNavigationBar: _loading ? null : _saveBar(),
      body: _loading
          ? const AiLoading()
          : ListView(
              padding: const EdgeInsets.fromLTRB(AiSpace.s2, AiSpace.s1, AiSpace.s2, AiSpace.s3),
              children: [
                _Hint('只保存到当前账号。密钥留空表示不修改。'),
                const SizedBox(height: AiSpace.s2),
                DropdownButtonFormField<String>(
                  initialValue: _providers.any((item) => item.id == _provider) ? _provider : null,
                  decoration: const InputDecoration(labelText: '默认模型服务'),
                  items: [
                    for (final provider in _providers)
                      DropdownMenuItem(value: provider.id, child: Text(provider.label)),
                  ],
                  onChanged: (value) {
                    if (value == null) return;
                    final next = _providers.where((item) => item.id == value).firstOrNull;
                    setState(() {
                      _provider = value;
                      _model = next?.models.isNotEmpty == true ? next!.models.first.id : '';
                    });
                  },
                ),
                const SizedBox(height: AiSpace.s1),
                DropdownButtonFormField<String>(
                  initialValue: selected?.models.any((item) => item.id == _model) == true ? _model : null,
                  decoration: const InputDecoration(labelText: '默认模型'),
                  items: [
                    for (final model in selected?.models ?? const <({String id, String label})>[])
                      DropdownMenuItem(value: model.id, child: Text(model.label)),
                  ],
                  onChanged: (value) {
                    if (value != null) setState(() => _model = value);
                  },
                ),
                const SizedBox(height: AiSpace.s3),
                const _SectionTitle('对话上限'),
                const SizedBox(height: AiSpace.s1),
                TextField(
                  controller: _maxToolCalls,
                  keyboardType: TextInputType.number,
                  decoration: const InputDecoration(
                    labelText: '单轮工具调用上限',
                    helperText: '一轮对话里最多允许模型调用多少次工具（读写文件、搜网页等）。'
                        '这是应用侧的保护，不是模型自身的限制：不设上限时，模型偶尔会'
                        '反复读同一个文件停不下来，一次对话就能把额度烧光。'
                        '到上限会先停下，再发一句就能继续。',
                    helperMaxLines: 4,
                  ),
                  onChanged: (_) => setState(() {}),
                ),
                const SizedBox(height: AiSpace.s3),
                const _SectionTitle('模型密钥'),
                for (final provider in _providers) ...[
                  const SizedBox(height: AiSpace.s1),
                  _SecretField(
                    controller: _secret(provider.id),
                    label: _statusLabel(provider.label, provider.id, provider.configured),
                    cleared: _cleared.contains(provider.id),
                    onChanged: (_) => setState(() => _cleared.remove(provider.id)),
                    onClear: () => setState(() {
                      _secret(provider.id).clear();
                      _cleared.add(provider.id);
                    }),
                  ),
                ],
                const SizedBox(height: AiSpace.s1),
                const _SectionTitle('Trilium'),
                const SizedBox(height: AiSpace.s1),
                TextField(
                  controller: _triliumUrl,
                  decoration: const InputDecoration(labelText: '地址'),
                  onChanged: (_) => setState(() {}),
                ),
                const SizedBox(height: AiSpace.s1),
                _SecretField(
                  controller: _secret('trilium'),
                  label: _statusLabel('ETAPI 令牌', 'trilium', _triliumConfigured),
                  cleared: _cleared.contains('trilium'),
                  onChanged: (_) => setState(() => _cleared.remove('trilium')),
                  onClear: () => setState(() {
                    _secret('trilium').clear();
                    _cleared.add('trilium');
                  }),
                ),
                const _SectionTitle('网页搜索'),
                const SizedBox(height: AiSpace.s1),
                _SecretField(
                  controller: _secret('tavily'),
                  label: _statusLabel('Tavily', 'tavily', _tavilyConfigured),
                  cleared: _cleared.contains('tavily'),
                  onChanged: (_) => setState(() => _cleared.remove('tavily')),
                  onClear: () => setState(() {
                    _secret('tavily').clear();
                    _cleared.add('tavily');
                  }),
                ),
                const SizedBox(height: AiSpace.s3),
                const _SectionTitle('访问令牌'),
                const SizedBox(height: AiSpace.half),
                _Hint('轮换后旧令牌立即失效。本机会改用新令牌，其他设备需要重新填写。'),
                const SizedBox(height: AiSpace.s1),
                OutlinedButton(
                  onPressed: _saving ? null : _rotateToken,
                  child: const Text('轮换访问令牌'),
                ),
              ],
            ),
    );
  }
}


/// 分组标题：比正文重一级、和上面拉开一段，不用正文样式假装标题。
class _SectionTitle extends StatelessWidget {
  const _SectionTitle(this.text);
  final String text;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.only(top: AiSpace.s2, bottom: AiSpace.s1),
      child: Text(text, style: theme.textTheme.titleSmall),
    );
  }
}

/// 表单里的说明文字。统一用次级色，不要黑着一块正文。
class _Hint extends StatelessWidget {
  const _Hint(this.text);
  final String text;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Text(
      text,
      style: theme.textTheme.bodySmall?.copyWith(
        color: AiTokens.of(context).muted,
        height: AiTokens.captionHeight,
      ),
    );
  }
}

/// 一处错误：浅红底 + 图标，不是裸红字。
class _ErrorLine extends StatelessWidget {
  const _ErrorLine(this.text);
  final String text;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: AiSpace.snug, vertical: AiSpace.s1),
      decoration: BoxDecoration(
        color: scheme.errorContainer,
        borderRadius: BorderRadius.circular(AiRadius.small),
      ),
      child: Row(
        children: [
          Icon(Icons.error_outline, size: 18, color: scheme.onErrorContainer),
          const SizedBox(width: AiSpace.s1),
          Expanded(
            child: Text(
              text,
              style: theme.textTheme.bodySmall?.copyWith(
                color: scheme.onErrorContainer,
                height: AiTokens.captionHeight,
              ),
            ),
          ),
        ],
      ),
    );
  }
}


/// 密钥输入框。
///
/// 「清除」原来是另起一行的 TextButton，三个密钥就是三行、还要各自和上面的
/// 输入框对齐。收进输入框尾部一个图标，同样能表达「这一项要清掉」，但不占行。
/// 清除后不立刻发请求：它只是把「提交时写空」记下来，真正落盘还要点保存。
class _SecretField extends StatelessWidget {
  const _SecretField({
    required this.controller,
    required this.label,
    required this.cleared,
    required this.onChanged,
    required this.onClear,
  });

  final TextEditingController controller;
  final String label;
  final bool cleared;
  final ValueChanged<String> onChanged;
  final VoidCallback onClear;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return TextField(
      controller: controller,
      obscureText: true,
      decoration: InputDecoration(
        labelText: label,
        // 已标记清除时给一句明确的话，否则清空输入框和「本来就没填过」
        // 看起来一模一样，用户不知道该不该再点保存。
        helperText: cleared ? '保存后会被清空' : null,
        suffixIcon: cleared
            ? null
            : IconButton(
                tooltip: '清除这一项',
                icon: const Icon(Icons.backspace_outlined, size: 18),
                onPressed: onClear,
                color: scheme.onSurfaceVariant,
              ),
      ),
      onChanged: onChanged,
    );
  }
}
