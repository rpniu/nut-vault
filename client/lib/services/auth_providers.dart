import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core/prefs.dart';
import '../models/resource.dart';
import 'api_service.dart';
import 'providers.dart';

/// 登录态。
enum AuthStatus {
  /// 启动时检查本地登录态。
  checking,

  /// 未登录。
  signedOut,

  /// 已登录。
  signedIn,
}

class AuthState {
  const AuthState(this.status, {this.user});

  final AuthStatus status;
  final User? user;
}

/// 登录态管理（决策 60）。
///
/// 启动时若本地有令牌，先取当前用户：成功直接进主页；令牌失效时由接口层自动
/// 续期，续期失败才回到登录页。网络不可达时先用缓存用户进入，避免离线打不开。
class AuthNotifier extends Notifier<AuthState> {
  @override
  AuthState build() => const AuthState(AuthStatus.checking);

  Future<void> restore() async {
    final Prefs prefs = ref.read(prefsProvider);
    if (!prefs.hasSession) {
      state = const AuthState(AuthStatus.signedOut);
      return;
    }

    try {
      final User user = await ref.read(apiServiceProvider).me();
      state = AuthState(AuthStatus.signedIn, user: user);
    } on AuthExpiredException {
      state = const AuthState(AuthStatus.signedOut);
    } on ApiException {
      final User? cached = prefs.user;
      state = cached == null
          ? const AuthState(AuthStatus.signedOut)
          : AuthState(AuthStatus.signedIn, user: cached);
    }
  }

  /// 登录成功后由登录页调用。
  void signedIn(User user) {
    state = AuthState(AuthStatus.signedIn, user: user);
  }

  /// 退出登录并清空本地令牌。
  Future<void> signOut() async {
    await ref.read(apiServiceProvider).logout();
    state = const AuthState(AuthStatus.signedOut);
  }

  /// 登录过期（接口层抛出）时回到登录页。
  void expired() {
    state = const AuthState(AuthStatus.signedOut);
  }
}

final NotifierProvider<AuthNotifier, AuthState> authProvider =
    NotifierProvider<AuthNotifier, AuthState>(AuthNotifier.new);

/// 主题模式，修改后立即生效并持久化（决策 58）。
class ThemeModeNotifier extends Notifier<ThemeMode> {
  @override
  ThemeMode build() => ref.watch(prefsProvider).themeMode;

  Future<void> setMode(ThemeMode mode) async {
    await ref.read(prefsProvider).setThemeMode(mode);
    state = mode;
  }
}

final NotifierProvider<ThemeModeNotifier, ThemeMode> themeModeProvider =
    NotifierProvider<ThemeModeNotifier, ThemeMode>(ThemeModeNotifier.new);
