/// 一台服务器上的一个账号 = `baseUrl` + `accessToken`。
///
/// 账号列表存在的理由：App 每次冷启动都停在连接页，如果只留「地址 / token」
/// 两个输入框，换一台服务器或换一个租户就得重新翻出 token 手打一遍。
/// 这里把登录过的组合存成一条，连接页上点一下就切过去。
///
/// **token 是凭证，只能进系统安全存储**（`flutter_secure_storage`），
/// 不进 `SharedPreferences`，也不写进日志。
class SavedAccount {
  const SavedAccount({
    required this.baseUrl,
    required this.token,
    this.accountId = '',
    this.lastUsedAt = '',
  });

  /// 服务器地址（已规范化，无尾斜杠）。
  final String baseUrl;

  /// access token。被「切换账号」清掉后是空串，条目保留。
  final String token;

  /// 服务端 `GET /api/config` 给的账号 id，例如 `default`。老版本或未连过时为空。
  final String accountId;

  /// 最近一次成功连接的 ISO 时间，用于排序。
  final String lastUsedAt;

  /// 稳定标识：换了 token 也算同一个账号（token 会轮换），换地址或换账号才是另一条。
  String get id => idFor(baseUrl, accountId);

  static String idFor(String baseUrl, String accountId) => '$baseUrl|$accountId';

  /// 列表上显示的主标题：优先账号 id，其次主机名。
  ///
  /// 端口不省：同一台机器上不同端口就是两套完全独立的数据，
  /// 只写 `192.168.1.10` 会让人以为两个条目重复了。
  String get label {
    if (accountId.isNotEmpty) return accountId;
    final uri = Uri.tryParse(baseUrl);
    if (uri == null || uri.host.isEmpty) return baseUrl;
    return uri.hasPort ? '${uri.host}:${uri.port}' : uri.host;
  }

  /// 副标题：完整地址（含协议）。同一台机器上 http 与 https 也是两套，
  /// 只写主机名看不出这一点。
  String get detail => baseUrl;

  bool get hasToken => token.trim().isNotEmpty;

  SavedAccount copyWith({String? baseUrl, String? token, String? accountId, String? lastUsedAt}) {
    return SavedAccount(
      baseUrl: baseUrl ?? this.baseUrl,
      token: token ?? this.token,
      accountId: accountId ?? this.accountId,
      lastUsedAt: lastUsedAt ?? this.lastUsedAt,
    );
  }

  static SavedAccount? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final baseUrl = '${raw['baseUrl'] ?? ''}'.trim();
    if (baseUrl.isEmpty) return null;
    return SavedAccount(
      baseUrl: baseUrl,
      token: '${raw['token'] ?? ''}',
      accountId: '${raw['accountId'] ?? ''}',
      lastUsedAt: '${raw['lastUsedAt'] ?? ''}',
    );
  }

  Map<String, Object?> toJson() => {
        'baseUrl': baseUrl,
        'token': token,
        'accountId': accountId,
        'lastUsedAt': lastUsedAt,
      };
}
