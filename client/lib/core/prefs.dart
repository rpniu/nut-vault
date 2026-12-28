import 'dart:convert';

import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../models/resource.dart';
import 'constants.dart';

/// 本地持久化的配置与登录态。
///
/// 服务端地址、令牌与主题都存 SharedPreferences：管理的是登录态而非敏感凭证，
/// 与任务卡选定的依赖一致；换成系统级安全存储只需替换这一层。
class Prefs {
  Prefs(this._prefs);

  final SharedPreferences _prefs;

  /// 本次会话的登录密码，只驻留内存，用于派生密码托管的密钥（决策 67）。
  ///
  /// 不落盘：进程退出或重新登录后需要重新输入，这是托管方案的安全前提。
  String? sessionPassword;

  /// 服务端地址，未配置时返回默认值。
  String get serverUrl {
    final String? value = _prefs.getString(PrefsKeys.serverUrl);
    if (value == null || value.trim().isEmpty) return kDefaultServerUrl;
    return value.trim();
  }

  Future<void> setServerUrl(String url) {
    return _prefs.setString(PrefsKeys.serverUrl, url.trim());
  }

  String? get accessToken => _prefs.getString(PrefsKeys.accessToken);

  String? get refreshToken => _prefs.getString(PrefsKeys.refreshToken);

  /// 本地是否持有完整的登录态。
  bool get hasSession {
    final String? access = accessToken;
    final String? refresh = refreshToken;
    return access != null && access.isNotEmpty && refresh != null && refresh.isNotEmpty;
  }

  /// 缓存的登录用户，未登录时为 null。
  User? get user {
    final String? raw = _prefs.getString(PrefsKeys.user);
    if (raw == null || raw.isEmpty) return null;
    try {
      final Object? decoded = jsonDecode(raw);
      if (decoded is Map<String, dynamic>) return User.fromJson(decoded);
    } on FormatException {
      return null;
    }
    return null;
  }

  /// 保存登录响应中的令牌与用户。
  Future<void> saveSession(AuthTokens tokens) async {
    await _prefs.setString(PrefsKeys.accessToken, tokens.accessToken);
    await _prefs.setString(PrefsKeys.refreshToken, tokens.refreshToken);

    final User? current = tokens.user;
    if (current != null) {
      await saveUser(current);
    }
  }

  /// 缓存用户信息（含待改密标记，决策 24），避免离线或冷启动时展示过期信息。
  Future<void> saveUser(User current) {
    return _prefs.setString(
      PrefsKeys.user,
      jsonEncode(<String, Object>{
        'id': current.id,
        'username': current.username,
        'role': current.role,
        'must_change_password': current.mustChangePassword,
      }),
    );
  }

  Future<void> clearSession() async {
    sessionPassword = null;
    await _prefs.remove(PrefsKeys.accessToken);
    await _prefs.remove(PrefsKeys.refreshToken);
    await _prefs.remove(PrefsKeys.user);
  }

  /// 主题模式，默认跟随系统。
  ThemeMode get themeMode {
    switch (_prefs.getString(PrefsKeys.themeMode)) {
      case 'light':
        return ThemeMode.light;
      case 'dark':
        return ThemeMode.dark;
      default:
        return ThemeMode.system;
    }
  }

  Future<void> setThemeMode(ThemeMode mode) {
    final String value = switch (mode) {
      ThemeMode.light => 'light',
      ThemeMode.dark => 'dark',
      ThemeMode.system => 'system',
    };
    return _prefs.setString(PrefsKeys.themeMode, value);
  }

  /// 用户已选择忽略/跳过的远端版本号（规范化后，例如 `1.2.0`）。
  String? get ignoredUpdateVersion {
    final String? value = _prefs.getString(PrefsKeys.ignoredUpdateVersion);
    if (value == null || value.trim().isEmpty) return null;
    return value.trim();
  }

  Future<void> setIgnoredUpdateVersion(String? version) {
    if (version == null || version.trim().isEmpty) {
      return _prefs.remove(PrefsKeys.ignoredUpdateVersion);
    }
    return _prefs.setString(PrefsKeys.ignoredUpdateVersion, version.trim());
  }

  /// 目录树各数据源已展开的节点键集合（格式为 `<source>:<path>`）。
  Set<String> get expandedDirs {
    final List<String>? list = _prefs.getStringList(PrefsKeys.expandedDirs);
    if (list == null || list.isEmpty) return <String>{};
    return list.toSet();
  }

  Future<void> setExpandedDirs(Set<String> keys) {
    if (keys.isEmpty) {
      return _prefs.remove(PrefsKeys.expandedDirs);
    }
    return _prefs.setStringList(PrefsKeys.expandedDirs, keys.toList()..sort());
  }
}
