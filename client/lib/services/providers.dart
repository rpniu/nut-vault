import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core/prefs.dart';
import 'api_service.dart';

/// 本地配置与登录态。
///
/// 由 `main` 在启动时用实际实例覆盖：SharedPreferences 的读取是异步的，
/// 先初始化再注入，各处即可同步访问。
final Provider<Prefs> prefsProvider = Provider<Prefs>((Ref ref) {
  throw UnimplementedError('prefsProvider 必须在 ProviderScope 中覆盖');
});

/// 接口客户端，随应用生命周期存活。
final Provider<ApiService> apiServiceProvider = Provider<ApiService>((Ref ref) {
  final ApiService api = ApiService(ref.watch(prefsProvider));
  ref.onDispose(api.close);
  return api;
});
