import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../services/auth_providers.dart';
import '../services/update_providers.dart';
import 'browser_page.dart';
import 'change_password_page.dart';
import 'login_page.dart';

/// 启动入口：按登录态决定显示启动页、登录页、强制改密页还是首页。
class RootGate extends ConsumerStatefulWidget {
  const RootGate({super.key});

  @override
  ConsumerState<RootGate> createState() => _RootGateState();
}

class _RootGateState extends ConsumerState<RootGate> {
  @override
  void initState() {
    super.initState();
    // 首帧之后再检查本地登录态与静默检查更新，避免在 build 中产生副作用。
    Future<void>.microtask(() {
      ref.read(authProvider.notifier).restore();
      ref.read(updateControllerProvider.notifier).checkSilently();
    });
  }

  @override
  Widget build(BuildContext context) {
    final AuthState auth = ref.watch(authProvider);

    switch (auth.status) {
      case AuthStatus.checking:
        return const Scaffold(body: Center(child: CircularProgressIndicator()));
      case AuthStatus.signedOut:
        return const LoginPage();
      case AuthStatus.signedIn:
        // 待改密账号只能停留在改密页（决策 24），服务端对业务接口同样返回 403。
        if (auth.user?.mustChangePassword ?? false) {
          return const ChangePasswordPage();
        }
        return BrowserPage(user: auth.user);
    }
  }
}
