import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'api_client.dart';
import 'app_update.dart';
import 'asr_client.dart';
import 'chat_models.dart';
import 'context_sources.dart';
import 'live_socket.dart';
import 'saved_account.dart';
import 'session_machine.dart';
import '../ui/voice_input.dart';

class SessionSummary {
  SessionSummary({required this.id, required this.title, required this.updatedAt});
  final String id;
  final String title;
  final String updatedAt;
}

class PersonDraft {
  String text = '';
  var mine = false;
  var note = false;
}

class PersonConsult {
  const PersonConsult({
    required this.personId,
    required this.name,
    required this.canOrganize,
    this.previewPath,
    this.selectedText,
  });

  final String personId;
  final String name;
  final bool canOrganize;
  final String? previewPath;
  final String? selectedText;
}

class AppController extends ChangeNotifier with WidgetsBindingObserver {
  AppController({FlutterSecureStorage? storage, ApiClient? api, LiveSocket? liveSocket})
      : storage = storage ?? const FlutterSecureStorage(),
        api = api ?? ApiClient() {
    socket = liveSocket ??
        LiveSocket(
          onMessage: machine.onServerMessage,
          onAuthRejected: _onAuthRejected,
          onStatus: (connected) {
            socketConnected = connected;
            if (connected && writeEnabled) machine.setWritePermission(true);
            if (connected && machine.currentSessionId != null) {
              machine.selectSession(machine.currentSessionId!);
            }
            notifyListeners();
          },
        );
    machine.onChanged = notifyListeners;
    machine.onSend = socket.send;
  }

  final FlutterSecureStorage storage;
  final ApiClient api;
  final SessionMachine machine = SessionMachine();
  late final LiveSocket socket;

  /// 语音识别。三个页面共用同一个实例：它只是 HTTP 客户端，无状态。
  late final AsrClient asr = AsrClient(api);

  final personDrafts = <String, PersonDraft>{};

  PersonDraft draftForPerson(String id) => personDrafts.putIfAbsent(id, PersonDraft.new);

  void clearPersonDrafts() => personDrafts.clear();

  String baseUrl = '';
  String token = '';
  ServerConfig? config;
  bool ready = false;
  bool socketConnected = false;
  bool writeEnabled = false;
  String? connectError;
  List<SessionSummary> sessions = [];
  bool restoringSession = false;

  String themeId = 'light';
  bool serif = false;
  double fontSize = 16;
  bool showProcess = true;
  bool attachDocument = false;
  String? selectedPreviewText;
  OpenDocument? openDocument;
  String? documentNotice;
  final List<ChatImage> draftImages = [];

  static const _baseKey = 'base-url';
  static const _tokenKey = 'access-token';
  static const _writeKey = 'write-permission';

  /// 账号列表在安全存储里的键。整条列表存成一个 JSON 串：
  /// 条目数量是个位数，不需要为省一次 IO 拆成多条 key。
  static const _accountsKey = 'saved-accounts';

  /// 登录过 / 连接过的账号，最近用的在前。
  ///
  /// 这是「连接页的账户列表」的数据源，也是冷启动自动重连的依据。
  List<SavedAccount> accounts = [];

  Future<void> loadSaved() async {
    baseUrl = await storage.read(key: _baseKey) ?? '';
    token = await storage.read(key: _tokenKey) ?? '';
    writeEnabled = (await storage.read(key: _writeKey)) == 'true';
    await _loadAccounts();
    final prefs = await SharedPreferences.getInstance();
    themeId = prefs.getString('appearance-theme') ?? 'light';
    if (themeId != 'light' && themeId != 'daylight' && themeId != 'monochrome') themeId = 'light';
    serif = prefs.getBool('appearance-serif') ?? false;
    fontSize = prefs.getDouble('appearance-font-size') ?? 16;
    showProcess = prefs.getBool('appearance-show-process') ?? true;
    attachDocument = prefs.getBool('attach-document') ?? false;
    // 上次选的模型。放在这里读，因为它必须在第一次 `ensureDraft()` 之前就位。
    final pinnedProvider = prefs.getString('chat-provider') ?? '';
    final pinnedModel = prefs.getString('chat-model') ?? '';
    final pinnedThinking = prefs.getString('chat-thinking') ?? '';
    if (pinnedProvider.isNotEmpty) _pinnedProvider = pinnedProvider;
    if (pinnedModel.isNotEmpty) _pinnedModel = pinnedModel;
    if (pinnedThinking.isNotEmpty) _pinnedThinking = pinnedThinking;
    WidgetsBinding.instance.addObserver(this);
    notifyListeners();
  }

  Future<String?> signIn(String rawBase, String rawToken) async {
    final normalized = normalizeBaseUrl(rawBase);
    if (normalized.isEmpty) return '请输入服务器地址';
    try {
      final health = await api.getJson(apiUri(normalized, '/health'));
      final authRequired = health['authRequired'] == true;
      if (authRequired && rawToken.trim().isEmpty) return '请输入 access token';
      final configJson = await api.getJson(
        apiUri(normalized, '/api/config'),
        token: rawToken.trim(),
      );
      config = ServerConfig.fromJson(configJson);
      baseUrl = normalized;
      token = rawToken.trim();
      connectError = null;
      ready = true;
      await storage.write(key: _baseKey, value: baseUrl);
      await storage.write(key: _tokenKey, value: token);
      await _rememberAccount();
      await socket.connect(webSocketUri(baseUrl), token: token);
      notifyListeners();
      return null;
    } on ApiException catch (error) {
      ready = false;
      return error.unauthorized ? '凭证无效' : error.message;
    }
  }

  /// 用已保存的账号登录：不要求用户再输 token。
  ///
  /// token 失效会得到「凭证无效」，此时条目保留（它记着地址和账号 id），
  /// 用户可以点它进编辑、补一个新 token——不要因为一次 401 就把人删掉。
  Future<String?> signInAccount(SavedAccount account) => signIn(account.baseUrl, account.token);

  /// 冷启动时用最近的账号自动连一次。
  ///
  /// 连接页每次都要手点「连接」是这个功能的由来：只要账号列表里最后那条
  /// 还有 token，就替用户连上；失败（token 过期、服务器没开）才停回连接页，
  /// 并把原因写在页面上，而不是当成崩溃一样什么都连不上。
  Future<void> autoConnect() async {
    if (ready) return;
    final last = accounts.isEmpty ? null : accounts.first;
    if (last == null || !last.hasToken) return;
    final error = await signIn(last.baseUrl, last.token);
    if (error != null) {
      // 列表里那条还在：用户在连接页点它就能重试或改 token。
      connectError = error == '凭证无效' ? '凭证已失效，请重新填写 access token' : error;
      notifyListeners();
    }
  }

  /// 从安全存储读出账号列表。读失败按空列表处理：连接页还能手工填。
  Future<void> _loadAccounts() async {
    try {
      final raw = await storage.read(key: _accountsKey);
      if (raw == null || raw.isEmpty) return;
      final parsed = jsonDecode(raw);
      if (parsed is! List) return;
      accounts = [
        for (final item in parsed) ?SavedAccount.fromJson(item),
      ];
    } on Object {
      // 存储里是坏数据（手工改过 / 旧格式）：忽略，不挡启动。
      accounts = [];
    }
  }

  Future<void> _saveAccounts() async {
    await storage.write(
      key: _accountsKey,
      value: jsonEncode([for (final account in accounts) account.toJson()]),
    );
  }

  /// 把当前 `baseUrl` / `token` / `accountId` 记成一条账号，并顶到最前。
  ///
  /// 同一个账号（地址 + 账号 id 相同）只保留一条，token 更新而不是新增；
  /// 换了租户或换了服务器才会多一条。
  Future<void> _rememberAccount() async {
    final accountId = config?.accountId ?? '';
    final entry = SavedAccount(
      baseUrl: baseUrl,
      token: token,
      accountId: accountId,
      lastUsedAt: DateTime.now().toUtc().toIso8601String(),
    );
    final next = <SavedAccount>[entry];
    for (final existing in accounts) {
      if (existing.id == entry.id) continue;
      next.add(existing);
    }
    accounts = next;
    await _saveAccounts();
  }

  /// 从账号列表里删掉一条。只删记录，不动服务器的任何数据。
  Future<void> removeAccount(SavedAccount account) async {
    accounts = [for (final item in accounts) if (item.id != account.id) item];
    await _saveAccounts();
    notifyListeners();
  }

  Future<void> adoptAccessToken(String next) async {
    token = next.trim();
    await storage.write(key: _tokenKey, value: token);
    await _rememberAccount();
    await socket.connect(webSocketUri(baseUrl), token: token);
    notifyListeners();
  }

  Future<void> refreshAfterAccountChange() async {
    final configJson = await api.getJson(apiUri(baseUrl, '/api/config'), token: token);
    config = ServerConfig.fromJson(configJson);
    await _rememberAccount();
    await socket.connect(webSocketUri(baseUrl), token: token);
    notifyListeners();
  }

  /// 查询 App 更新。
  ///
  /// 走本服务而不是直连 fir：fir 的 token 是账号级凭据，
  /// 客户端包可被解包，token 绝不能进安装包。详见服务端 `src/app-update`。
  ///
  /// 平台由 `defaultTargetPlatform` 决定；Android 尚未上传过包时，
  /// 服务端会返回 `available:false`，调用方按「暂无」处理即可。
  ///
  /// 失败时返回 null 而不是抛异常：更新检查是附加功能，
  /// 它坏掉不该影响「更多」页面其它内容。
  Future<AppUpdateInfo?> checkAppUpdate() async {
    if (baseUrl.isEmpty) return null;
    final platform = defaultTargetPlatform == TargetPlatform.android ? 'android' : 'ios';
    try {
      final payload = await _guard(
        api.getJson(apiUri(baseUrl, '/api/app/update', {'platform': platform}), token: token),
      );
      return AppUpdateInfo.tryParse(payload);
    } on ApiException {
      return null;
    }
  }

  Future<T> _guard<T>(Future<T> future) async {
    try {
      return await future;
    } on ApiException catch (error) {
      if (error.unauthorized) _onAuthRejected();
      rethrow;
    }
  }

  Future<void> refreshSessions() => _guard(_refreshSessions());

  Future<void> _refreshSessions() async {
    final payload = await api.getJson(apiUri(baseUrl, '/api/sessions'), token: token);
    sessions = _readSessionList(payload['sessions']);
    notifyListeners();
  }

  /// 心得对话用的独立会话（plan_reflections_chat.md §7.4）。
  /// 它不出现在聊天列表里，join 时也不会覆盖 `lastActiveSessionId`。
  String? reflectionsSessionId;

  /// 进入人物分析前的全局会话。离开人物页时切回去。
  String? _chatBeforePerson;

  /// 人物页「自动整理」开关（plan_people_reply §4）。两端共用 `app_state` 里的同一个值。
  bool autoOrganize = true;

  Future<bool> loadAutoOrganize() => _guard(_loadAutoOrganize());

  Future<bool> _loadAutoOrganize() async {
    try {
      final payload = await api.getJson(apiUri(baseUrl, '/api/app-state'), token: token);
      final effective = payload['autoOrganizeEffective'] ?? payload['autoOrganize'];
      autoOrganize = effective is bool ? effective : true;
    } on ApiException {
      // 读不到就沿用上次的值，不挡人物页。
    }
    notifyListeners();
    return autoOrganize;
  }

  Future<bool> setAutoOrganize(bool enabled) => _guard(_setAutoOrganize(enabled));

  Future<bool> _setAutoOrganize(bool enabled) async {
    final payload = await api.sendJson(
      'PUT',
      apiUri(baseUrl, '/api/app-state/auto-organize'),
      token: token,
      body: {'enabled': enabled},
    );
    final effective = payload['autoOrganizeEffective'];
    autoOrganize = effective is bool ? effective : enabled;
    notifyListeners();
    return autoOrganize;
  }

  Future<List<SessionSummary>> personSessions(String personId) => _guard(_personSessions(personId));

  Future<List<SessionSummary>> _personSessions(String personId) async {
    final payload = await api.getJson(apiUri(baseUrl, '/api/people/$personId/sessions'), token: token);
    return _readSessionList(payload['sessions']);
  }

  Future<SessionSummary> createPersonSession(String personId) => _guard(_createPersonSession(personId));

  Future<SessionSummary> _createPersonSession(String personId) async {
    final payload = await api.sendJson(
      'POST',
      apiUri(baseUrl, '/api/people/$personId/sessions'),
      token: token,
      body: {},
    );
    final session = payload['session'];
    return SessionSummary(
      id: session is Map ? '${session['id'] ?? ''}' : '',
      title: session is Map ? '${session['title'] ?? ''}' : '',
      updatedAt: session is Map ? '${session['updatedAt'] ?? ''}' : '',
    );
  }

  List<SessionSummary> _readSessionList(Object? raw) {
    final next = <SessionSummary>[];
    if (raw is List) {
      for (final item in raw) {
        if (item is! Map) continue;
        next.add(SessionSummary(
          id: '${item['id'] ?? ''}',
          title: '${item['title'] ?? ''}',
          updatedAt: '${item['updatedAt'] ?? ''}',
        ));
      }
    }
    return next;
  }

  /// 把右侧（或咨询页）的发送切到这个人的分析会话，并记住原来的全局会话。
  void adoptPersonSession(String sessionId) {
    if (sessionId.isEmpty) return;
    final current = machine.currentSessionId;
    final currentIsGlobal = current != null && sessions.any((session) => session.id == current);
    if (_chatBeforePerson == null && currentIsGlobal && current != sessionId) {
      _chatBeforePerson = current;
    }
    if (current != sessionId) openSession(sessionId);
  }

  /// 离开人物页：回到进入前的全局会话。人物资料不动。
  void leavePersonChat() {
    final back = _chatBeforePerson;
    _chatBeforePerson = null;
    final current = machine.currentSessionId;
    if (back != null && sessions.any((session) => session.id == back)) {
      if (current != back) openSession(back);
      return;
    }
    if (current != null && sessions.any((session) => session.id == current)) return;
    if (sessions.isNotEmpty) openSession(sessions.first.id);
  }

  /// 「待应用」角标数字，进心得首页与一轮对话结束后刷新。
  int pendingBadge = 0;

  /// 应用一条待应用提案。
  ///
  /// 返回 null 表示成功；否则返回一句能直接展示的话。放在 controller 里而不是
  /// 气泡组件里：应用完后要刷新角标，而角标属于控制器状态；两个入口
  /// （气泡里的「应用」与「待应用」列表）必须走同一条路径，否则成功一边
  /// 刷新、失败一边静默，界面立刻对不上。
  Future<String?> applyPending(String id) async {
    try {
      final payload = await api.sendJson(
        'POST',
        apiUri(baseUrl, '/api/pending/$id/apply'),
        token: token,
        body: const {},
      );
      final status = '${payload['status'] ?? ''}';
      if (payload['ok'] == false && status == 'stale') {
        return '原文已被改动或移动，提案已失效。';
      }
      if (payload['ok'] == false && payload['error'] == 'conflict') {
        return '原文在这期间被改动过，提案已失效。';
      }
      final indexSynced = payload['indexSynced'];
      return indexSynced == false ? '已应用，但索引暂未更新，下次会自动修复。' : null;
    } on ApiException catch (error) {
      if (error.unauthorized) return null;
      return error.statusCode == 409 ? '原文在这期间被改动过，提案已失效。' : error.message;
    } finally {
      unawaited(refreshPendingBadge().catchError((_) {}));
    }
  }

  /// 打开心得对话：读 `app_state.reflectionsSessionId`，
  /// 会话不存在就新建一个并回写。返回可用的会话 id。
  Future<String?> openReflectionsSession() => _guard(_openReflectionsSession());

  Future<String?> _openReflectionsSession() async {
    final state = await api.getJson(apiUri(baseUrl, '/api/app-state'), token: token);
    final stored = state['reflectionsSessionId'];
    final storedId = stored is String && stored.isNotEmpty ? stored : null;
    if (storedId != null) {
      // 会话可能已被删除（本机或别的客户端），确认存在后再用。
      try {
        if (await _sessionExists(storedId)) {
          reflectionsSessionId = storedId;
          notifyListeners();
          return storedId;
        }
      } on ApiException {
        // 探测失败时退回新建，避免卡在弹层门口。
      }
    }
    final created = await _createSession();
    if (created.id.isEmpty) return null;
    await api.sendJson(
      'POST',
      apiUri(baseUrl, '/api/app-state/reflections-session'),
      token: token,
      body: {'sessionId': created.id},
    );
    reflectionsSessionId = created.id;
    notifyListeners();
    return created.id;
  }

  /// 心得会话被 `GET /api/sessions` 过滤掉了，所以单独探测。
  Future<bool> _sessionExists(String sessionId) async {
    try {
      await api.getJson(apiUri(baseUrl, '/api/sessions/$sessionId'), token: token);
      return true;
    } on ApiException catch (error) {
      if (error.statusCode == 404) return false;
      rethrow;
    }
  }

  Future<void> refreshPendingBadge() => _guard(_refreshPendingBadge());

  Future<void> _refreshPendingBadge() async {
    final payload = await api.getJson(apiUri(baseUrl, '/api/pending'), token: token);
    final badge = payload['badge'];
    pendingBadge = badge is num ? badge.toInt() : 0;
    notifyListeners();
  }

  Future<SessionSummary> createSession() => _guard(_createSession());

  Future<SessionSummary> _createSession() async {
    final payload = await api.sendJson(
      'POST',
      apiUri(baseUrl, '/api/sessions'),
      token: token,
      body: {},
    );
    final session = payload['session'];
    final summary = SessionSummary(
      id: session is Map ? '${session['id'] ?? ''}' : '',
      title: session is Map ? '${session['title'] ?? ''}' : '',
      updatedAt: session is Map ? '${session['updatedAt'] ?? ''}' : '',
    );
    await _refreshSessions();
    return summary;
  }

  Future<void> renameSession(String id, String title) => _guard(_renameSession(id, title));

  Future<void> _renameSession(String id, String title) async {
    await api.sendJson(
      'PATCH',
      apiUri(baseUrl, '/api/sessions/$id'),
      token: token,
      body: {'title': title},
    );
    await _refreshSessions();
  }

  /// 可勾选的领域（plan_experts §4）。判据在服务端：有非空 `rules.md` 的子目录。
  Future<List<String>> loadExperts() => _guard(_loadExperts());

  Future<List<String>> _loadExperts() async {
    final payload = await api.getJson(apiUri(baseUrl, '/api/experts'), token: token);
    final raw = payload['experts'];
    if (raw is! List) return const [];
    return raw
        .whereType<Map>()
        .map((item) => '${item['id'] ?? ''}')
        .where((id) => id.isNotEmpty)
        .toList(growable: false);
  }

  /// 新建领域。服务端一次性建目录、`rules.md` 与空的 `index.md`，已存在则拒绝。
  Future<void> createExpert(String id) => _guard(_createExpert(id));

  Future<void> _createExpert(String id) async {
    await api.sendJson(
      'POST',
      apiUri(baseUrl, '/api/experts'),
      token: token,
      body: {'id': id},
    );
  }

  /// 设置这条会话勾选的领域。`[]` 表示清空。
  ///
  /// 服务端会再校验一次数量与路径段；这里先挡住明显的错误，避免一次无用往返。
  Future<void> setSessionExperts(String id, List<String> experts) =>
      _guard(_setSessionExperts(id, experts));

  Future<void> _setSessionExperts(String id, List<String> experts) async {
    if (experts.length > 2) throw ArgumentError('最多勾选 2 个领域');
    await api.sendJson(
      'PATCH',
      apiUri(baseUrl, '/api/sessions/$id'),
      token: token,
      body: {'experts': experts},
    );
    machine.runtimeOf(id).experts = experts.isEmpty ? null : List<String>.from(experts);
    notifyListeners();
  }

  Future<void> deleteSession(String id) => _guard(_deleteSession(id));

  Future<void> _deleteSession(String id) async {
    await api.sendJson('DELETE', apiUri(baseUrl, '/api/sessions/$id'), token: token);
    await _refreshSessions();
  }

  /// 打开一条会话。
  ///
  /// 会话历史里记着上次用的模型，但用户可能刚刚主动切过。这里把「用户主动选的」
  /// 盖回去：既然他选了 Command Code，打开一条旧 DeepSeek 会话后再说一句话，
  /// 不该又发去 DeepSeek。历史只在这条会话本身就是用户最后待的地方时才原样采用。
  void openSession(String sessionId) {
    machine.selectSession(sessionId);
    final runtime = machine.runtimeOf(sessionId);
    if (_pinnedProvider != null && runtime.lastProvider != _pinnedProvider) {
      runtime.lastProvider = _pinnedProvider;
      runtime.lastModel = _pinnedModel ?? runtime.lastModel;
      runtime.lastThinkingEffort = _pinnedThinking ?? runtime.lastThinkingEffort;
    }
  }

  bool sendChat(String text, {PersonConsult? person, bool organize = false}) {
    final sessionId = machine.currentSessionId;
    final active = config;
    final runtime = machine.current;
    final outgoing = organize ? '整理目前新增的内容。' : text;
    if (sessionId == null || active == null || outgoing.trim().isEmpty) return false;
    if (!socket.isOpen) {
      machine.runtimeOf(sessionId).errorMessage = '未连接';
      notifyListeners();
      return false;
    }
    if (runtime?.isBusy == true) {
      machine.cancelCurrent();
      return true;
    }
    final provider = runtime?.lastProvider?.isNotEmpty == true
        ? runtime!.lastProvider!
        : draftProvider;
    final model = runtime?.lastModel?.isNotEmpty == true ? runtime!.lastModel! : draftModel;
    final thinking = runtime?.lastThinkingEffort?.isNotEmpty == true
        ? runtime!.lastThinkingEffort!
        : draftThinking;
    final bubble = DisplayMessage(
      id: 'local-${DateTime.now().microsecondsSinceEpoch}',
      role: 'user',
      text: outgoing.trim(),
      images: organize
          ? const []
          : [
              for (final image in draftImages) ChatImage(url: image.url, path: image.path),
            ],
    );
    machine.runtimeOf(sessionId).messages.add(bubble);
    return _dispatchChat(
      sessionId: sessionId,
      active: active,
      runtime: runtime,
      outgoing: outgoing,
      provider: provider,
      model: model,
      thinking: thinking,
      person: person,
      organize: organize,
      bubble: bubble,
    );
  }

  /// 把一条已经进列表的用户气泡真正发出去。
  ///
  /// 从 `sendChat` 里拆出来是为了让语音路径复用**同一条气泡**：
  /// 识别完成时那条占位气泡已经在列表里了，如果再走一遍 `sendChat`，
  /// 界面上会出现两条一样的话——一条识别结果、一条重复发送。
  bool _dispatchChat({
    required String sessionId,
    required ServerConfig active,
    required SessionRuntime? runtime,
    required String outgoing,
    required String provider,
    required String model,
    required String thinking,
    required PersonConsult? person,
    required bool organize,
    required DisplayMessage bubble,
  }) {
    final modelChoice = active.findModel(provider, model);
    List<Map<String, String>>? images;
    // 图片以气泡上已经显示的那一份为准：手打和语音都要发同一份。
    // 直接读 `draftImages` 的话，语音这条走的是「先建气泡、识别完再发」，
    // 中途草稿被清掉，气泡上有图、请求里却没有。
    if (!organize && bubble.images.isNotEmpty) {
      if (modelChoice?.vision != true) {
        machine.runtimeOf(sessionId).messages.remove(bubble);
        machine.runtimeOf(sessionId).errorMessage = '当前模型不支持图片，请切换到视觉模型后再发送';
        notifyListeners();
        return false;
      }
      images = [
        for (final image in bubble.images) {'url': image.url, if (image.path != null) 'path': image.path!},
      ];
    }
    final preview = person != null ? person.previewPath : (attachDocument ? openDocument?.path : null);
    final selection = person != null ? person.selectedText : (attachDocument ? selectedPreviewText : null);
    // 先把「正在生成」的落点占住，再发出去：这两件事必须在同一帧发生，
    // 否则按完发送到服务端 `chatStart` 回来之间，界面上什么都没动。
    machine.beginTurn(sessionId);
    socket.send(chatMessagePayload(
      sessionId: sessionId,
      content: outgoing.trim(),
      provider: provider,
      model: model,
      thinkingEffort: thinking,
      images: organize ? null : images,
      previewPath: preview,
      selectedPreviewText: selection,
      threadPath: person == null ? null : 'people/${person.personId}',
      captureJob: organize ? 'organize' : null,
      focusPersonId: machine.runtimeOf(sessionId).selectedFocusPersonId,
    ));
    // 选定只对这一次发送有效：服务端会把它记在会话上，之后以服务端为准。
    // 不清掉的话，下一轮客户端又把它传一遍，会盖掉服务端随后更新的选定。
    machine.runtimeOf(sessionId).selectedFocusPersonId = null;
    if (!organize) draftImages.clear();
    if (person == null && attachDocument) selectedPreviewText = null;
    notifyListeners();
    return true;
  }

  /// 重新生成某一条回答（App 侧入口）。
  ///
  /// 模型沿用这条回答当时用的 provider / model / thinking：用户点「重新生成」
  /// 通常是「这次答得不好，再答一次」，不是「换个模型」。想换模型，先用
  /// 输入框上方那一行切，再发新消息。
  bool regenerateChat(String sessionId, String messageId) {
    final active = config;
    final runtime = machine.runtimeOf(sessionId);
    if (active == null) return false;
    if (!socket.isOpen) {
      runtime.errorMessage = '未连接';
      notifyListeners();
      return false;
    }
    final provider = runtime.lastProvider?.isNotEmpty == true ? runtime.lastProvider! : draftProvider;
    final model = runtime.lastModel?.isNotEmpty == true ? runtime.lastModel! : draftModel;
    final thinking = runtime.lastThinkingEffort?.isNotEmpty == true
        ? runtime.lastThinkingEffort!
        : draftThinking;
    final ok = machine.regenerate(
      sessionId,
      messageId,
      regeneratePayload(
        sessionId: sessionId,
        messageId: messageId,
        provider: provider,
        model: model,
        thinkingEffort: thinking,
      ),
    );
    notifyListeners();
    return ok;
  }

  /// 语音发送：先插一条「正在识别」的占位气泡，识别回来原地换成文字再发给 AI。
  ///
  /// 为什么要占位而不是先转完再插消息：识别通常要 1~5 秒，
  /// 期间界面上什么都没有，用户会以为录音丢了、反复按。
  /// 占位气泡本身就是「你的话已经收到」的确认。
  ///
  /// 返回占位消息的 id，失败时调用方靠它找到那条气泡重试。
  String? beginVoiceMessage({
    required String sessionId,
    required Uint8List bytes,
    PersonConsult? person,
  }) {
    if (!socket.isOpen) {
      machine.runtimeOf(sessionId).errorMessage = '未连接';
      notifyListeners();
      return null;
    }
    // 草稿里的图片要跟着语音这条一起发：用户先选图再按住说话，
    // 手打会带上图、语音却不带，同一条消息两种结果。这里在创建气泡时就
    // 把图放进去，气泡上立刻能看到，发送也走同一份。
    final images = [
      for (final image in draftImages) ChatImage(url: image.url, path: image.path),
    ];
    final message = DisplayMessage(
      id: 'local-${DateTime.now().microsecondsSinceEpoch}',
      role: 'user',
      transcribing: true,
      images: images,
    );
    machine.runtimeOf(sessionId).messages.add(message);
    notifyListeners();
    unawaited(_runVoiceMessage(
      sessionId: sessionId,
      message: message,
      bytes: bytes,
      person: person,
    ));
    return message.id;
  }

  /// 重试一条失败的语音消息。用服务端留着的 `clipId`，不需要重录。
  Future<void> retryVoiceMessage({
    required String sessionId,
    required DisplayMessage message,
    PersonConsult? person,
  }) async {
    final clipId = message.transcribeClipId;
    if (clipId == null) return;
    message
      ..transcribeError = null
      ..transcribing = true;
    notifyListeners();
    AsrOutcome outcome;
    try {
      outcome = await asr.retry(baseUrl, token: token, clipId: clipId);
    } on ApiException catch (error) {
      outcome = AsrOutcome(
        text: '',
        failure: AsrFailure(message: error.message, statusCode: error.statusCode, clipId: clipId),
      );
    }
    _applyVoiceOutcome(sessionId: sessionId, message: message, outcome: outcome, person: person);
  }

  /// 放弃一条失败的语音消息，把气泡从列表里拿掉。
  void discardVoiceMessage({required String sessionId, required DisplayMessage message}) {
    machine.runtimeOf(sessionId).messages.remove(message);
    notifyListeners();
  }

  Future<void> _runVoiceMessage({
    required String sessionId,
    required DisplayMessage message,
    required Uint8List bytes,
    PersonConsult? person,
  }) async {
    AsrOutcome outcome;
    try {
      outcome = await transcribeVoice(
        client: asr,
        baseUrl: baseUrl,
        token: token,
        bytes: bytes,
      );
    } on ApiException catch (error) {
      // 连接层失败（离线/超时）没有 clipId，只能重录。
      outcome = AsrOutcome(
        text: '',
        failure: AsrFailure(message: error.message, statusCode: error.statusCode),
      );
    } catch (error) {
      // 兜底：绝不能因为一个没预料到的异常让占位气泡永远停在「正在识别」。
      // 之前只 catch 了 `ApiException`，超时/协议异常会漏出来，
      // 气泡就一直是三个点在跳，用户以为卡死。
      outcome = AsrOutcome(
        text: '',
        failure: AsrFailure(message: '识别失败：$error', statusCode: 0),
      );
    }
    _applyVoiceOutcome(sessionId: sessionId, message: message, outcome: outcome, person: person);
  }

  void _applyVoiceOutcome({
    required String sessionId,
    required DisplayMessage message,
    required AsrOutcome outcome,
    required PersonConsult? person,
  }) {
    if (outcome.failure != null) {
      message
        ..transcribing = false
        ..transcribeError = outcome.failure!.message
        ..transcribeClipId = outcome.failure!.clipId;
      notifyListeners();
      return;
    }
    // 静音/太短：不是错误，直接把占位气泡撤掉，不留一条空消息。
    if (outcome.isEmpty) {
      machine.runtimeOf(sessionId).messages.remove(message);
      notifyListeners();
      return;
    }
    message
      ..transcribing = false
      ..transcribeError = null
      ..text = outcome.text
      ..transcribeClipId = null;
    notifyListeners();
    // 识别完才真正发给 AI。复用这条占位气泡，不再插新的。
    _sendExistingBubble(sessionId: sessionId, bubble: message, person: person);
  }

  /// 把一条已经显示在列表里的用户消息发出去（语音路径专用）。
  bool _sendExistingBubble({
    required String sessionId,
    required DisplayMessage bubble,
    PersonConsult? person,
  }) {
    final active = config;
    if (active == null || !socket.isOpen) {
      machine.runtimeOf(sessionId).errorMessage = socket.isOpen ? '配置未就绪' : '未连接';
      notifyListeners();
      return false;
    }
    final runtime = machine.current;
    final provider = runtime?.lastProvider?.isNotEmpty == true
        ? runtime!.lastProvider!
        : draftProvider;
    final model = runtime?.lastModel?.isNotEmpty == true ? runtime!.lastModel! : draftModel;
    final thinking = runtime?.lastThinkingEffort?.isNotEmpty == true
        ? runtime!.lastThinkingEffort!
        : draftThinking;
    return _dispatchChat(
      sessionId: sessionId,
      active: active,
      runtime: runtime,
      outgoing: bubble.text,
      provider: provider,
      model: model,
      thinking: thinking,
      person: person,
      organize: false,
      bubble: bubble,
    );
  }

  String draftProvider = '';
  String draftModel = '';
  String draftThinking = '';

  /// 用户上次主动选的服务商 / 模型。
  ///
  /// 只存在本地，重启后仍是这一套。取值优先级：
  /// 本次会话用过的（runtime）> 用户主动选过的（这里）> 服务端默认。
  ///
  /// 少了中间这一层就会出「每次重启都回到 DeepSeek」：`SessionRuntime` 是内存
  /// 对象，一重启就没了，于是永远掉回 `config.defaultProvider`，用户会觉得自己
  /// 选的 Command Code 每次都被改回去。
  String? _pinnedProvider;
  String? _pinnedModel;
  String? _pinnedThinking;

  void ensureDraft() {
    final active = config;
    final runtime = machine.current;
    if (active == null) return;
    draftProvider = runtime?.lastProvider?.isNotEmpty == true
        ? runtime!.lastProvider!
        : (_pinnedProvider ?? active.defaultProvider);
    draftModel = runtime?.lastModel?.isNotEmpty == true
        ? runtime!.lastModel!
        : (_pinnedModel ?? active.defaultModel);
    draftThinking = runtime?.lastThinkingEffort?.isNotEmpty == true
        ? runtime!.lastThinkingEffort!
        : (_pinnedThinking ?? active.defaultThinkingEffort);
    draftThinking = active.alignThinking(draftProvider, draftModel, draftThinking);
    if (runtime != null) {
      runtime.lastProvider = draftProvider;
      runtime.lastModel = draftModel;
      runtime.lastThinkingEffort = draftThinking;
    }
  }

  void chooseProvider(String provider) {
    final active = config;
    if (active == null) return;
    draftProvider = provider;
    final models = active.modelsFor(provider);
    draftModel = models.isEmpty ? active.defaultModel : models.first.id;
    draftThinking = active.alignThinking(draftProvider, draftModel, draftThinking);
    _storeDraft();
  }

  void chooseModel(String modelId) {
    final active = config;
    if (active == null) return;
    draftModel = modelId;
    draftThinking = active.alignThinking(draftProvider, draftModel, draftThinking);
    _storeDraft();
  }

  void chooseThinking(String thinking) {
    draftThinking = thinking;
    _storeDraft();
  }

  void _storeDraft() {
    // 记到本地：只在内存 runtime 上改的话，重启就丢了。
    _pinnedProvider = draftProvider;
    _pinnedModel = draftModel;
    _pinnedThinking = draftThinking;
    _persistDraft();
    final runtime = machine.current;
    if (runtime == null) return;
    runtime.lastProvider = draftProvider;
    runtime.lastModel = draftModel;
    runtime.lastThinkingEffort = draftThinking;
    notifyListeners();
  }

  /// 把用户主动选的模型写进本地存储。失败不提示：下次启动退回服务端默认即可。
  Future<void> _persistDraft() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('chat-provider', draftProvider);
    await prefs.setString('chat-model', draftModel);
    await prefs.setString('chat-thinking', draftThinking);
  }

  void dismissError(String sessionId) {
    machine.runtimeOf(sessionId).errorMessage = null;
    notifyListeners();
  }

  void showSessionError(String sessionId, String message) {
    machine.runtimeOf(sessionId).errorMessage = message;
    notifyListeners();
  }

  void dismissConnectionError() {
    machine.connectionError = null;
    notifyListeners();
  }

  Future<void> setTheme(String id) async {
    themeId = id;
    notifyListeners();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('appearance-theme', id);
  }

  Future<void> setSerif(bool value) async {
    serif = value;
    notifyListeners();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool('appearance-serif', value);
  }

  Future<void> setFontSize(double value) async {
    fontSize = value;
    notifyListeners();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setDouble('appearance-font-size', value);
  }

  Future<void> setShowProcess(bool value) async {
    showProcess = value;
    notifyListeners();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool('appearance-show-process', value);
  }

  Future<void> setAttachDocument(bool value) async {
    attachDocument = value;
    if (!value) selectedPreviewText = null;
    notifyListeners();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool('attach-document', value);
  }

  void setSelectedPreview(String text) {
    final trimmed = text.trim();
    if (trimmed.isEmpty) return;
    selectedPreviewText = trimmed;
    notifyListeners();
  }

  void clearSelectedPreview() {
    selectedPreviewText = null;
    notifyListeners();
  }

  void addDraftImage(ChatImage image) {
    draftImages.add(image);
    notifyListeners();
  }

  void removeDraftImage(ChatImage image) {
    draftImages.remove(image);
    notifyListeners();
  }

  Future<List<FileHit>> searchFiles(String query) => _quiet(_searchFiles(query));

  Future<List<FileHit>> _searchFiles(String query) async {
    final payload = await api.getJson(apiUri(baseUrl, '/api/files', {'q': query}), token: token);
    final raw = payload['files'];
    if (raw is! List) return [];
    return [
      for (final item in raw)
        if (item is Map)
          FileHit(path: '${item['path'] ?? ''}', name: item['name'] as String?, source: '${item['source'] ?? ''}'),
    ].where((item) => item.path.isNotEmpty).toList();
  }

  Future<List<CommandHit>> searchCommands(String query) => _quiet(_searchCommands(query));

  Future<List<CommandHit>> _searchCommands(String query) async {
    final payload = await api.getJson(apiUri(baseUrl, '/api/commands', {'q': query}), token: token);
    final raw = payload['commands'];
    if (raw is! List) return [];
    return [
      for (final item in raw)
        if (item is Map) CommandHit(name: '${item['name'] ?? ''}', prompt: '${item['prompt'] ?? ''}'),
    ].where((item) => item.name.isNotEmpty).toList();
  }

  Future<void> truncateSession(String sessionId, String messageId) async {
    await _guard(api.sendJson(
      'POST',
      apiUri(baseUrl, '/api/sessions/$sessionId/truncate'),
      token: token,
      body: {'messageId': messageId},
    ));
    machine.selectSession(sessionId);
  }

  Future<void> compactSession(String sessionId, int keepRecentRounds) async {
    await _guard(api.sendJson(
      'POST',
      apiUri(baseUrl, '/api/sessions/$sessionId/compact'),
      token: token,
      body: {'keepRecentRounds': keepRecentRounds},
    ));
    machine.selectSession(sessionId);
  }

  Future<List<TreeEntry>> loadTree(String path) => _guard(_loadTree(path));

  /// 一级页的根目录列表，带篇数。根是固定的几个概念入口，由服务端给，
  /// 这样「Trilium 没启用就不列它」这条规则只在服务端写一次。
  Future<List<TreeEntry>> loadTreeRoots() => _guard(_loadTreeRoots());

  Future<List<TreeEntry>> _loadTreeRoots() async {
    final payload = await api.getJson(apiUri(baseUrl, '/api/documents/roots'), token: token);
    return _parseTreeEntries(payload);
  }

  Future<List<TreeEntry>> _loadTree(String path) async {
    final payload = await api.getJson(apiUri(baseUrl, '/api/documents/tree', {'path': path}), token: token);
    return _parseTreeEntries(payload);
  }

  List<TreeEntry> _parseTreeEntries(Map<String, Object?> payload) {
    final raw = payload['entries'];
    if (raw is! List) return [];
    return [
      for (final item in raw)
        if (item is Map)
          TreeEntry(
            name: '${item['name'] ?? ''}',
            path: '${item['path'] ?? ''}',
            kind: '${item['kind'] ?? ''}',
            count: item['count'] is num ? (item['count'] as num).toInt() : 0,
          ),
    ];
  }

  Future<bool> openDocumentAt(String path) async {
    try {
      final payload = await _guard(_loadDocument(path));
      openDocument = payload;
      documentNotice = null;
      notifyListeners();
      return true;
    } on ApiException catch (error) {
      openDocument = null;
      documentNotice = error.statusCode == 404 ? '文件不存在或已被删除' : error.message;
      notifyListeners();
      return false;
    }
  }

  /// 把一篇心得挂成「正在看」的上下文。
  ///
  /// 不能借道 [openDocumentAt]：那个接口走 `/api/documents/content`，只认
  /// `knowledge_base/` 与 `distill/` 两个根，心得文件一律返回「Document path not allowed」。
  /// 而「拿去问这篇」本来也不该顺带把文档浏览器的预览切换掉——它只是给这一轮
  /// 对话带一句「用户正在看哪篇」。
  ///
  /// 服务端只把 `previewPath` 拼进这一轮的提示词（`buildPreviewContextSuffix`），
  /// 不读文件内容，所以这里只需要路径与标题。
  Future<void> attachReflectionContext(String path, {String title = ''}) async {
    final trimmed = path.trim();
    if (trimmed.isEmpty) return;
    openDocument = OpenDocument(
      path: trimmed,
      title: title.trim().isEmpty ? null : title.trim(),
      content: '',
      kind: 'text',
    );
    documentNotice = null;
    attachDocument = true;
    notifyListeners();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool('attach-document', true);
  }

  Future<OpenDocument> _loadDocument(String path) async {
    final payload = await api.getJson(apiUri(baseUrl, '/api/documents/content', {'path': path}), token: token);
    return OpenDocument(
      path: '${payload['path'] ?? path}',
      title: payload['title'] as String?,
      content: '${payload['content'] ?? ''}',
      kind: '${payload['kind'] ?? 'unsupported'}',
    );
  }

  Future<String?> saveDocument(String path, String content) async {
    try {
      await _guard(api.sendJson(
        'PUT',
        apiUri(baseUrl, '/api/documents/content'),
        token: token,
        body: {'path': path, 'content': content},
      ));
      if (openDocument?.path == path) {
        openDocument = OpenDocument(
          path: path,
          title: openDocument?.title,
          content: content,
          kind: openDocument?.kind ?? 'text',
        );
      }
      notifyListeners();
      return null;
    } on ApiException catch (error) {
      if (error.statusCode == 404) {
        openDocument = null;
        documentNotice = '文件不存在或已被删除';
        notifyListeners();
      }
      return error.statusCode == 404 ? '文件不存在或已被删除' : error.message;
    }
  }

  void closeDocument() {
    openDocument = null;
    notifyListeners();
  }

  /// 「上下文来源」：每轮必带的内容各占多少 token，并允许逐块修改。
  ///
  /// 走 `_guard`：这块数据和别的请求一样会因令牌失效而 401。
  Future<ContextOverview> loadContextSources() => _guard(_loadContextSources());

  Future<ContextOverview> _loadContextSources() async {
    // 带上当前会话：折叠状态属于这条会话自己，不带就只能看到心得那条。
    final sessionId = machine.currentSessionId;
    final payload = await api.getJson(
      apiUri(baseUrl, '/api/context/sources', sessionId == null ? null : {'sessionId': sessionId}),
      token: token,
    );
    final overview = ContextOverview.tryParse(payload);
    if (overview == null) {
      throw ApiException(500, '上下文来源返回格式不对');
    }
    return overview;
  }

  /// 提交改动的块。服务端逐条处理，一条失败不影响其他条。
  ///
  /// 注意不能用 `sendJson`：局部失败时服务端返回 **400 且带完整结果体**，
  /// 而 `sendJson` 见到 4xx 直接抛异常，丢掉的正是「哪一条没成、为什么」。
  Future<ContextSaveResult> saveContextSources(
    Map<String, String> updates,
  ) => _guard(_saveContextSources(updates));

  Future<ContextSaveResult> _saveContextSources(Map<String, String> updates) async {
    // 与其它需要读错误体的请求保持一致，这里直接按「成功/失败都要 body」处理。
    final result = await api.sendJsonAllowError(
      'PUT',
      apiUri(baseUrl, '/api/context/sources'),
      token: token,
      body: {
        'updates': [
          for (final entry in updates.entries) {'id': entry.key, 'content': entry.value},
        ],
      },
    );
    final parsed = ContextSaveResult.from(result.body);
    if (result.statusCode >= 400 && parsed.failed.isEmpty) {
      // 没有任何逐条信息时，退回服务端的整体错误文案。
      throw ApiException(result.statusCode, result.error ?? '保存失败');
    }
    return parsed;
  }

  Future<List<UsageDay>> loadUsageDaily(int days) => _guard(_loadUsageDaily(days));
  Future<List<UsageDay>> _loadUsageDaily(int days) async {
    final payload = await api.getJsonAny(apiUri(baseUrl, '/api/usage/daily', {'days': '$days'}), token: token);
    if (payload is! List) return [];
    return [
      for (final item in payload)
        if (item is Map)
          UsageDay(
            date: '${item['date'] ?? ''}',
            totalTokens: _num(item['totalTokens']),
            totalCost: _num(item['totalCost']),
          ),
    ];
  }

  Future<List<UsageStat>> loadUsageStats() => _guard(_loadUsageStats());

  Future<List<UsageStat>> _loadUsageStats() async {
    final payload = await api.getJsonAny(apiUri(baseUrl, '/api/usage/stats'), token: token);
    if (payload is! List) return [];
    return [
      for (final item in payload)
        if (item is Map)
          UsageStat(
            provider: '${item['provider'] ?? ''}',
            model: '${item['model'] ?? ''}',
            inputTokens: _num(item['inputTokens']),
            outputTokens: _num(item['outputTokens']),
            billingOutputTokens: _num(item['billingOutputTokens']),
            cost: _num(item['cost']),
          ),
    ];
  }

  Future<void> flushUsage() => _guard(api.sendJson('POST', apiUri(baseUrl, '/api/usage/flush'), token: token));

  Future<T> _quiet<T>(Future<T> future) async {
    try {
      return await future;
    } on ApiException catch (error) {
      if (error.unauthorized) _onAuthRejected();
      rethrow;
    }
  }

  Future<void> setWriteEnabled(bool enabled) async {
    writeEnabled = enabled;
    await storage.write(key: _writeKey, value: enabled ? 'true' : 'false');
    machine.setWritePermission(enabled);
    notifyListeners();
  }

  /// 退出当前账号，回到连接页。
  ///
  /// 只清掉「当前正在用哪个」的指针和内存里的数据；账号列表里的那条
  /// 记录保留，用户下次在连接页点它就能直接回来，不用重打 token。
  /// 要彻底移除某条记录，用 [removeAccount]。
  Future<void> logout() async {
    machine.logout();
    clearPersonDrafts();
    await socket.stop();
    await storage.delete(key: _tokenKey);
    token = '';
    ready = false;
    connectError = null;
    notifyListeners();
  }

  void _onAuthRejected() {
    ready = false;
    connectError = '凭证无效';
    clearPersonDrafts();
    notifyListeners();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      socket.resume();
    } else if (state == AppLifecycleState.paused || state == AppLifecycleState.detached) {
      socket.pause();
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }
}

double _num(Object? value) {
  if (value is num) return value.toDouble();
  return double.tryParse('$value') ?? 0;
}

class OpenDocument {
  const OpenDocument({required this.path, this.title, required this.content, required this.kind});

  final String path;
  final String? title;
  final String content;
  final String kind;

  /// 只读根：`distill` 是 AI 生成的派生物（服务端拒绝写入），`trilium` 是外部笔记。
  /// 两者都能看，但不该给出编辑入口——点了保存只会收到一条 400。
  bool get readOnly => path.startsWith('distill/') || path == 'distill' || path == 'trilium' || path.startsWith('trilium/');

  bool get canSave => kind == 'text' && !readOnly;
  String get displayTitle => (title != null && title!.isNotEmpty) ? title! : path;
}

class TreeEntry {
  const TreeEntry({required this.name, required this.path, required this.kind, this.count = 0});
  final String name;
  final String path;
  final String kind;

  /// 目录里递归统计的正文篇数。文件恒为 0。
  final int count;
}

class FileHit {
  const FileHit({required this.path, this.name, required this.source});
  final String path;
  final String? name;
  final String source;
  String get label => (name != null && name!.isNotEmpty) ? name! : path;
}

class CommandHit {
  const CommandHit({required this.name, required this.prompt});
  final String name;
  final String prompt;
}

class UsageDay {
  const UsageDay({required this.date, required this.totalTokens, required this.totalCost});
  final String date;
  final double totalTokens;
  final double totalCost;
}

class UsageStat {
  const UsageStat({
    required this.provider,
    required this.model,
    required this.inputTokens,
    required this.outputTokens,
    required this.billingOutputTokens,
    required this.cost,
  });

  final String provider;
  final String model;
  final double inputTokens;
  final double outputTokens;
  final double billingOutputTokens;
  final double cost;
}
