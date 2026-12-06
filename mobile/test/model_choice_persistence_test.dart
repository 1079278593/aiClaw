import 'package:aiclaw_mobile/src/api_client.dart';
import 'package:aiclaw_mobile/src/app_controller.dart';
import 'package:aiclaw_mobile/src/chat_models.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 模型选择必须活过重启。
///
/// 原来的状态只挂在内存里的 `SessionRuntime` 上，重启就没了，于是永远退回
/// `config.defaultProvider`。用户选的是 Command Code，重启后又被改回 DeepSeek，
/// 会觉得「我明明选了，怎么每次都是它」。
class _Api extends ApiClient {
  @override
  Future<Map<String, Object?>> getJson(Uri uri, {String token = ''}) async => const {};
}

/// 内存版 secure storage：测试里不需要真实钥匙串，只验证「读写一致」。
class _MemoryStorage extends FlutterSecureStorage {
  const _MemoryStorage();

  static final _values = <String, String>{};

  @override
  Future<String?> read({required String key, IOSOptions? iOptions, AndroidOptions? aOptions, LinuxOptions? lOptions, WebOptions? webOptions, MacOsOptions? mOptions, WindowsOptions? wOptions}) async => _values[key];

  @override
  Future<void> write({required String key, required String? value, IOSOptions? iOptions, AndroidOptions? aOptions, LinuxOptions? lOptions, WebOptions? webOptions, MacOsOptions? mOptions, WindowsOptions? wOptions}) async {
    if (value == null) {
      _values.remove(key);
    } else {
      _values[key] = value;
    }
  }
}

/// 只实现 `ensureDraft` 需要的那几项。
ServerConfig _config() => ServerConfig.fromJson({
  'availableProviders': ['deepseek', 'commandcode'],
  'providers': {
    'deepseek': {
      'models': [
        {'id': 'deepseek-v4-flash', 'label': 'v4-flash'},
      ],
    },
    'commandcode': {
      'models': [
        {'id': 'z-ai/glm-5.3-flash', 'label': 'glm-5.3-flash'},
      ],
    },
  },
  'defaultProvider': 'deepseek',
  'defaultModel': 'deepseek-v4-flash',
  'defaultThinkingEffort': 'high',
  'triliumEnabled': false,
  'authRequired': false,
  'accountId': 'me',
});

AppController _controller() => AppController(api: _Api(), storage: const _MemoryStorage())
  ..baseUrl = 'http://example.invalid:3000'
  ..token = 't'
  ..config = _config();

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  testWidgets('选过的服务商在重启后还在，不会掉回默认', (tester) async {
    final first = _controller();
    // 模拟：冷启动读本地存储 → 用户切到 Command Code。
    await first.loadSaved();
    first.ensureDraft();
    expect(first.draftProvider, 'deepseek', reason: '没选过时用服务端默认');

    first.chooseProvider('commandcode');
    first.ensureDraft();
    expect(first.draftProvider, 'commandcode');
    // 写本地是异步的，等它落定。
    await tester.pump();

    // 重启：同一份 SharedPreferences，新的 controller。
    final second = _controller();
    await second.loadSaved();
    second.ensureDraft();

    expect(second.draftProvider, 'commandcode',
        reason: '上次选的 Command Code 必须活过重启');
    expect(second.draftModel, 'z-ai/glm-5.3-flash');
  });

  testWidgets('没选过时仍然跟随服务端默认（不会凭空钉住一个值）', (tester) async {
    final controller = _controller();
    await controller.loadSaved();
    controller.ensureDraft();
    expect(controller.draftProvider, 'deepseek');
    expect(controller.draftModel, 'deepseek-v4-flash');
  });

  testWidgets('打开旧会话不会把用户当前的选择改回去', (tester) async {
    final controller = _controller();
    await controller.loadSaved();
    controller.ensureDraft();
    controller.chooseProvider('commandcode');
    await tester.pump();

    // 一条以前用 DeepSeek 跑过的会话。
    controller.openSession('old-session');
    final runtime = controller.machine.runtimeOf('old-session');
    runtime.lastProvider = 'deepseek';
    runtime.lastModel = 'deepseek-v4-flash';

    // 再打开一次（服务端回的历史会把 runtime 覆盖成 DeepSeek）。
    controller.openSession('old-session');
    expect(controller.machine.runtimeOf('old-session').lastProvider, 'commandcode',
        reason: '用户主动选的服务商优先于会话历史');
  });
}
