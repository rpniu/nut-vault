import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core/prefs.dart';
import '../models/resource.dart';
import '../widgets/directory_tree.dart';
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
  AuthState build() {
    // Prefs 已在 runApp 前同步就绪，直接据此决定首屏，避免每次冷启动都卡在 SplashGatePage 白页/转圈。
    final Prefs prefs = ref.read(prefsProvider);
    if (!prefs.hasSession) {
      return const AuthState(AuthStatus.signedOut);
    }
    final User? cached = prefs.user;
    if (cached != null) {
      Future.microtask(restore);
      return AuthState(AuthStatus.signedIn, user: cached);
    }
    return const AuthState(AuthStatus.checking);
  }

  Future<void> restore() async {
    final Prefs prefs = ref.read(prefsProvider);
    if (!prefs.hasSession) {
      state = const AuthState(AuthStatus.signedOut);
      return;
    }

    final User? cached = prefs.user;
    if (cached != null) {
      // 有缓存用户信息时立即乐观进入，避免服务端断联或慢网络时在启动页长时间转圈。
      if (state.status != AuthStatus.signedIn) {
        state = AuthState(AuthStatus.signedIn, user: cached);
      }
      try {
        final User user = await ref.read(apiServiceProvider).me();
        final bool changed = user.id != cached.id ||
            user.username != cached.username ||
            user.role != cached.role ||
            user.mustChangePassword != cached.mustChangePassword;
        if (changed) {
          unawaited(prefs.saveUser(user));
          if (state.status == AuthStatus.signedIn) {
            state = AuthState(AuthStatus.signedIn, user: user);
          }
        }
      } on AuthExpiredException {
        if (state.status == AuthStatus.signedIn) {
          state = const AuthState(AuthStatus.signedOut);
        }
      } on Object {
        // 离线、超时或响应异常时保留当前缓存用户状态，避免卡死。
      }
      return;
    }

    try {
      final User user = await ref.read(apiServiceProvider).me();
      unawaited(prefs.saveUser(user));
      state = AuthState(AuthStatus.signedIn, user: user);
    } on AuthExpiredException {
      state = const AuthState(AuthStatus.signedOut);
    } on Object {
      // 本地仍有有效会话凭证时，网络抖动/超时不应直接踢回登录页。
      state = const AuthState(AuthStatus.signedIn);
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

  /// 退出登录并清空本地令牌及云端目录展开状态。
  Future<void> signOut() async {
    await ref.read(apiServiceProvider).logout();
    ref.read(currentPathProvider.notifier).reset();
    ref.read(expandedDirsProvider.notifier).clearSource(BrowserSource.cloud);
    ref.read(confirmedEmptyDirsProvider.notifier).clearSource(BrowserSource.cloud);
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
