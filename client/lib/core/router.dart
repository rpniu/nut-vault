import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../pages/browser_page.dart';
import '../pages/change_password_page.dart';
import '../pages/local_saved_page.dart';
import '../pages/login_page.dart';
import '../pages/search_page.dart';
import '../pages/settings_page.dart';
import '../services/auth_providers.dart';
import '../services/update_providers.dart';

/// 应用路由路径常量。
class AppRoutes {
  static const String checking = '/checking';
  static const String login = '/login';
  static const String changePassword = '/change-password';
  static const String home = '/';
  static const String settings = '/settings';
  static const String search = '/search';
  static const String localSaved = '/local-saved';
}

/// 启动态占位页：首帧后恢复登录态，延后静默检查更新以减少启动卡顿。
class SplashGatePage extends ConsumerStatefulWidget {
  const SplashGatePage({super.key});

  @override
  ConsumerState<SplashGatePage> createState() => _SplashGatePageState();
}

class _SplashGatePageState extends ConsumerState<SplashGatePage> {
  Timer? _updateTimer;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      ref.read(authProvider.notifier).restore();
      _updateTimer = Timer(const Duration(milliseconds: 1200), () {
        if (!mounted) return;
        ref.read(updateControllerProvider.notifier).checkSilently();
      });
    });
  }

  @override
  void dispose() {
    _updateTimer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final ColorScheme scheme = Theme.of(context).colorScheme;
    return Scaffold(
      body: Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            Container(
              width: 52,
              height: 52,
              decoration: BoxDecoration(
                gradient: const LinearGradient(
                  begin: Alignment.topLeft,
                  end: Alignment.bottomRight,
                  colors: <Color>[Color(0xFF2B8BFF), Color(0xFF005EC9)],
                ),
                borderRadius: BorderRadius.circular(15),
              ),
              child: const Icon(Icons.inventory_2_rounded, size: 26, color: Colors.white),
            ),
            const SizedBox(height: 16),
            SizedBox(
              width: 22,
              height: 22,
              child: CircularProgressIndicator(strokeWidth: 2.2, color: scheme.primary),
            ),
          ],
        ),
      ),
    );
  }
}

/// 全局 GoRouter 实例 Provider，集中管理登录态路由守卫（redirect）。
final Provider<GoRouter> appRouterProvider = Provider<GoRouter>((Ref ref) {
  final ValueNotifier<int> refreshTick = ValueNotifier<int>(0);
  ref.listen<AuthState>(authProvider, (AuthState? previous, AuthState next) {
    refreshTick.value++;
  });
  ref.onDispose(refreshTick.dispose);

  return GoRouter(
    initialLocation: AppRoutes.checking,
    refreshListenable: refreshTick,
    redirect: (BuildContext context, GoRouterState state) {
      final AuthState auth = ref.read(authProvider);
      final String loc = state.matchedLocation;

      switch (auth.status) {
        case AuthStatus.checking:
          return loc == AppRoutes.checking ? null : AppRoutes.checking;
        case AuthStatus.signedOut:
          return loc == AppRoutes.login ? null : AppRoutes.login;
        case AuthStatus.guest:
          if (loc == AppRoutes.checking || loc == AppRoutes.login || loc == AppRoutes.changePassword) {
            return AppRoutes.home;
          }
          return null;
        case AuthStatus.signedIn:
          final bool mustChange = auth.user?.mustChangePassword ?? false;
          if (mustChange) {
            return loc == AppRoutes.changePassword ? null : AppRoutes.changePassword;
          }
          if (loc == AppRoutes.checking || loc == AppRoutes.login || loc == AppRoutes.changePassword) {
            return AppRoutes.home;
          }
          return null;
      }
    },
    routes: <RouteBase>[
      GoRoute(
        path: AppRoutes.checking,
        builder: (BuildContext context, GoRouterState state) => const SplashGatePage(),
      ),
      GoRoute(
        path: AppRoutes.login,
        builder: (BuildContext context, GoRouterState state) => const LoginPage(),
      ),
      GoRoute(
        path: AppRoutes.changePassword,
        builder: (BuildContext context, GoRouterState state) => const ChangePasswordPage(),
      ),
      GoRoute(
        path: AppRoutes.home,
        builder: (BuildContext context, GoRouterState state) {
          return Consumer(
            builder: (BuildContext context, WidgetRef widgetRef, _) {
              final user = widgetRef.watch(authProvider.select((AuthState s) => s.user));
              return BrowserPage(user: user);
            },
          );
        },
      ),
      GoRoute(
        path: AppRoutes.settings,
        builder: (BuildContext context, GoRouterState state) => const SettingsPage(),
      ),
      GoRoute(
        path: AppRoutes.search,
        builder: (BuildContext context, GoRouterState state) => const SearchPage(),
      ),
      GoRoute(
        path: AppRoutes.localSaved,
        builder: (BuildContext context, GoRouterState state) => const LocalSavedPage(),
      ),
    ],
  );
});
