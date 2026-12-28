import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'core/prefs.dart';
import 'core/router.dart';
import 'core/theme.dart';
import 'services/app_info_provider.dart';
import 'services/auth_providers.dart';
import 'services/providers.dart';
import 'widgets/update_floating_banner.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  // 仅等待本地 SharedPreferences 读取，不阻塞首帧等待 PackageInfo 等平台通道调用。
  final SharedPreferences sharedPrefs = await SharedPreferences.getInstance();

  runApp(
    ProviderScope(
      // Riverpod 3 默认会对失败的 FutureProvider/AsyncNotifier 做指数退避重试，
      // 关闭全局自动重试，避免服务端断联时一直转圈等待。
      retry: (int retryCount, Object error) => null,
      overrides: [
        prefsProvider.overrideWithValue(Prefs(sharedPrefs)),
        appInfoProvider.overrideWithValue(AppInfo.fallback),
      ],
      child: const NutVaultApp(),
    ),
  );
}

/// 应用根组件：主题、声明式路由（go_router）与全局悬浮更新提示。
class NutVaultApp extends ConsumerWidget {
  const NutVaultApp({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final ThemeMode mode = ref.watch(themeModeProvider);
    final router = ref.watch(appRouterProvider);

    return MaterialApp.router(
      title: 'NutVault',
      debugShowCheckedModeBanner: false,
      theme: buildTheme(Brightness.light),
      darkTheme: buildTheme(Brightness.dark),
      themeMode: mode,
      routerConfig: router,
      builder: (BuildContext context, Widget? child) {
        return Stack(
          children: <Widget>[
            ?child,
            const UpdateFloatingBanner(),
          ],
        );
      },
    );
  }
}
