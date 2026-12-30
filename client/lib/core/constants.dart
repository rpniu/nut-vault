/// 客户端全局常量。
///
/// 服务端地址在登录页配置（设置页只读展示），这里是首次使用时的默认值：
/// 手机真机填局域网 IP，Android 模拟器用 10.0.2.2 访问宿主机，
/// Windows 桌面用 localhost。
library;

/// 默认服务端地址。
const String kDefaultServerUrl = 'http://localhost:8080';

/// 应用版本号，打包时通过 `--dart-define=APP_VERSION=x.y.z` 注入。
const String kAppVersion = String.fromEnvironment('APP_VERSION', defaultValue: '0.0.0-dev');

/// 构建号，打包时通过 `--dart-define=APP_BUILD_NUMBER=n` 注入。
const String kAppBuildNumber = String.fromEnvironment('APP_BUILD_NUMBER', defaultValue: '0');

/// GitHub Releases 仓库（owner/repo），用于软件内检测与下载更新。
const String kGithubRepo = String.fromEnvironment('GITHUB_REPO', defaultValue: 'rpniu/nut-vault');

/// 分片大小，与服务端保持一致。
const int kChunkSize = 5 * 1024 * 1024;

/// 本地存储的键名。
class PrefsKeys {
  static const String serverUrl = 'server_url';
  static const String accessToken = 'access_token';
  static const String refreshToken = 'refresh_token';
  static const String user = 'user';
  static const String themeMode = 'theme_mode';
  static const String ignoredUpdateVersion = 'ignored_update_version';
  static const String expandedDirs = 'expanded_dirs';
}

/// 资源类型标识，与服务端 kind 字段一致。
class ResourceKinds {
  static const String image = 'image';
  static const String video = 'video';
  static const String audio = 'audio';
  static const String text = 'text';
  static const String pdf = 'pdf';
  static const String archive = 'archive';
  static const String other = 'other';
}

/// 用户角色。
class UserRoles {
  static const String admin = 'admin';
  static const String user = 'user';
}
