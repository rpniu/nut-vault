import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'core/prefs.dart';
import 'core/theme.dart';
import 'pages/root_gate.dart';
import 'services/auth_providers.dart';
import 'services/providers.dart';
import 'widgets/update_floating_banner.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final SharedPreferences sharedPrefs = await SharedPreferences.getInstance();

  runApp(
    ProviderScope(
      overrides: [prefsProvider.overrideWithValue(Prefs(sharedPrefs))],
      child: const NutVaultApp(),
    ),
  );
}

/// 应用根组件：主题、启动入口与全局悬浮更新提示。
class NutVaultApp extends ConsumerWidget {
  const NutVaultApp({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final ThemeMode mode = ref.watch(themeModeProvider);

    return MaterialApp(
      title: 'NutVault',
      debugShowCheckedModeBanner: false,
      theme: buildTheme(Brightness.light),
      darkTheme: buildTheme(Brightness.dark),
      themeMode: mode,
      home: const RootGate(),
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
