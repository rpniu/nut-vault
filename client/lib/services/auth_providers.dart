import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core/prefs.dart';
import '../models/resource.dart';
import 'api_service.dart';
import 'browser_providers.dart';
import 'providers.dart';

/// 登录态。
enum AuthStatus {
  /// 启动时检查本地登录态。
  checking,

  /// 未登录。
  signedOut,

  /// 已跳过登录，先浏览内部功能。
  guest,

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

    final User? cached = prefs.user;
    if (cached != null) {
      // 有缓存用户信息时立即乐观进入，避免服务端断联或慢网络时在启动页长时间转圈。
      state = AuthState(AuthStatus.signedIn, user: cached);
      try {
        final User user = await ref.read(apiServiceProvider).me();
        if (state.status == AuthStatus.signedIn &&
            (user.id != cached.id ||
                user.username != cached.username ||
                user.role != cached.role ||
                user.mustChangePassword != cached.mustChangePassword)) {
          state = AuthState(AuthStatus.signedIn, user: user);
        }
      } on AuthExpiredException {
        if (state.status == AuthStatus.signedIn) {
          state = const AuthState(AuthStatus.signedOut);
        }
      } on ApiException {
        // 离线或超时时保留当前缓存用户状态。
      }
      return;
    }

    try {
      final User user = await ref.read(apiServiceProvider).me();
      state = AuthState(AuthStatus.signedIn, user: user);
    } on AuthExpiredException {
      state = const AuthState(AuthStatus.signedOut);
    } on ApiException {
      state = const AuthState(AuthStatus.signedOut);
    }
  }

  /// 登录成功后由登录页调用，同时强制刷新资源列表与目录树，避免残留「登录已过期」错误态。
  void signedIn(User user) {
    state = AuthState(AuthStatus.signedIn, user: user);
    ref.invalidate(resourceListProvider);
    ref.invalidate(directoryChildrenProvider);
  }

  /// 跳过登录，先进入内部界面浏览。
  void continueAsGuest() {
    state = const AuthState(AuthStatus.guest);
  }

  /// 跳转到登录页（不区分访客/已登录状态）。
  void showLogin() {
    state = const AuthState(AuthStatus.signedOut);
  }

  /// 退出登录并清空本地令牌。
  Future<void> signOut() async {
    await ref.read(apiServiceProvider).logout();
    ref.read(currentPathProvider.notifier).reset();
    state = const AuthState(AuthStatus.signedOut);
  }

  /// 登录过期（接口层抛出）时回到登录页；访客态保持当前页面，由界面提示登录。
  void expired() {
    if (state.status != AuthStatus.signedIn) return;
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
