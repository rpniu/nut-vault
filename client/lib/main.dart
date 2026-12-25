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
  final List<Object> startup = await Future.wait<Object>(<Future<Object>>[
    SharedPreferences.getInstance(),
    AppInfo.load(),
  ]);
  final SharedPreferences sharedPrefs = startup[0] as SharedPreferences;
  final AppInfo appInfo = startup[1] as AppInfo;

  runApp(
    ProviderScope(
      overrides: [
        prefsProvider.overrideWithValue(Prefs(sharedPrefs)),
        appInfoProvider.overrideWithValue(appInfo),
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
