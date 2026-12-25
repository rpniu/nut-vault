import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:package_info_plus/package_info_plus.dart';

import '../core/constants.dart';

/// 应用运行时元信息（版本来自编译期常量，包名由 `package_info_plus` 读取）。
class AppInfo {
  const AppInfo({
    required this.version,
    required this.buildNumber,
    this.packageName = '',
  });

  final String version;
  final String buildNumber;
  final String packageName;

  bool get isDevBuild => version == '0.0.0-dev' || version.endsWith('-dev');

  /// 默认回退值（测试环境或平台插件不可用时使用）。
  static const AppInfo fallback = AppInfo(
    version: kAppVersion,
    buildNumber: kAppBuildNumber,
  );

  /// 安全读取安装包版本信息，避免启动或测试环境因插件异常中断。
  static Future<AppInfo> load() async {
    try {
      final PackageInfo info = await PackageInfo.fromPlatform();
      // pubspec.yaml 中的 1.0.0+1 属于平台包元数据，普通 flutter run 不应把它当作软件更新版本。
      final String resolvedVersion = kAppVersion.trim();
      final String resolvedBuild = kAppBuildNumber.trim();
      return AppInfo(
        version: resolvedVersion,
        buildNumber: resolvedBuild,
        packageName: info.packageName,
      );
    } on MissingPluginException {
      return fallback;
    } on PlatformException {
      return fallback;
    } on Object {
      return fallback;
    }
  }
}

/// 全局应用版本信息 Provider。可在 `main.dart` 启动时 override 为真实平台读取值。
final Provider<AppInfo> appInfoProvider = Provider<AppInfo>((Ref ref) => AppInfo.fallback);
