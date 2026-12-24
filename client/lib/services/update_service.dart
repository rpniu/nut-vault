import 'dart:io';

import 'package:dio/dio.dart';
import 'package:file_selector/file_selector.dart';
import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';

import '../core/constants.dart';
import 'android_saver.dart';

/// GitHub Release 中的单个可下载产物。
class ReleaseAsset {
  const ReleaseAsset({
    required this.name,
    required this.downloadUrl,
    required this.size,
  });

  final String name;
  final String downloadUrl;
  final int size;

  factory ReleaseAsset.fromJson(Map<String, dynamic> json) {
    return ReleaseAsset(
      name: json['name'] as String? ?? '',
      downloadUrl: json['browser_download_url'] as String? ?? '',
      size: (json['size'] as num?)?.toInt() ?? 0,
    );
  }
}

/// GitHub Release 最新发行版信息。
class AppReleaseInfo {
  const AppReleaseInfo({
    required this.tagName,
    required this.name,
    required this.body,
    required this.htmlUrl,
    required this.publishedAt,
    required this.assets,
  });

  final String tagName;
  final String name;
  final String body;
  final String htmlUrl;
  final DateTime? publishedAt;
  final List<ReleaseAsset> assets;

  /// 去掉前导 v 的规范版本号，例如 `v1.2.3` → `1.2.3`。
  String get version => normalizeVersion(tagName);

  factory AppReleaseInfo.fromJson(Map<String, dynamic> json) {
    final List<dynamic> rawAssets = json['assets'] as List<dynamic>? ?? const <dynamic>[];
    final DateTime? published = DateTime.tryParse(json['published_at'] as String? ?? '');
    return AppReleaseInfo(
      tagName: json['tag_name'] as String? ?? '',
      name: json['name'] as String? ?? '',
      body: json['body'] as String? ?? '',
      htmlUrl: json['html_url'] as String? ?? '',
      publishedAt: published,
      assets: rawAssets
          .whereType<Map<String, dynamic>>()
          .map(ReleaseAsset.fromJson)
          .where((ReleaseAsset a) => a.name.isNotEmpty && a.downloadUrl.isNotEmpty)
          .toList(),
    );
  }
}

/// 更新检查结果。
class UpdateCheckResult {
  const UpdateCheckResult({
    required this.currentVersion,
    required this.release,
    required this.hasUpdate,
    required this.asset,
  });

  final String currentVersion;
  final AppReleaseInfo release;
  final bool hasUpdate;

  /// 匹配当前平台的可下载产物（Android 为 `.apk`，Windows 为 `-windows.zip`）。
  final ReleaseAsset? asset;
}

/// 更新服务异常，message 为可直接展示给用户的中文文案。
class UpdateException implements Exception {
  const UpdateException(this.message);

  final String message;

  @override
  String toString() => message;
}

/// 去掉版本号前导 `v` 与 `+build` 后缀，便于比较。
String normalizeVersion(String raw) {
  String cleaned = raw.trim();
  if (cleaned.startsWith('v') || cleaned.startsWith('V')) {
    cleaned = cleaned.substring(1);
  }
  final int plusIndex = cleaned.indexOf('+');
  if (plusIndex >= 0) {
    cleaned = cleaned.substring(0, plusIndex);
  }
  return cleaned;
}

/// 语义化版本号比较：返回 `< 0` 表示 a < b，`0` 表示相等，`> 0` 表示 a > b。
///
/// 相同主/次/修订号下，正式版高于预发布版（如 `1.0.0 > 1.0.0-dev`），
/// 避免打包未注入版本号的开发包被误判为「已是最新」。
int compareVersions(String a, String b) {
  final String na = normalizeVersion(a);
  final String nb = normalizeVersion(b);

  final List<String> partsA = na.split('-');
  final List<String> partsB = nb.split('-');
  final List<int> numsA = partsA[0]
      .split('.')
      .map((String s) => int.tryParse(s) ?? 0)
      .toList();
  final List<int> numsB = partsB[0]
      .split('.')
      .map((String s) => int.tryParse(s) ?? 0)
      .toList();

  final int maxLen = numsA.length > numsB.length ? numsA.length : numsB.length;
  for (int i = 0; i < maxLen; i++) {
    final int va = i < numsA.length ? numsA[i] : 0;
    final int vb = i < numsB.length ? numsB[i] : 0;
    if (va != vb) return va.compareTo(vb);
  }

  final bool preA = partsA.length > 1;
  final bool preB = partsB.length > 1;
  if (preA == preB) {
    return preA ? partsA.sublist(1).join('-').compareTo(partsB.sublist(1).join('-')) : 0;
  }
  return preA ? -1 : 1;
}

/// 按目标平台匹配 GitHub Release 中对应的客户端安装包。
///
/// 命名契约见 `.github/workflows/release.yml`：
/// - Android：`nutvault-client-<ver>.apk`
/// - Windows：`nutvault-client-<ver>-windows.zip`
ReleaseAsset? selectAssetForPlatform(List<ReleaseAsset> assets, TargetPlatform platform) {
  if (platform == TargetPlatform.android) {
    for (final ReleaseAsset asset in assets) {
      final String lower = asset.name.toLowerCase();
      if (lower.endsWith('.apk') && lower.contains('nutvault-client')) {
        return asset;
      }
    }
    for (final ReleaseAsset asset in assets) {
      if (asset.name.toLowerCase().endsWith('.apk')) return asset;
    }
    return null;
  }

  if (platform == TargetPlatform.windows) {
    for (final ReleaseAsset asset in assets) {
      final String lower = asset.name.toLowerCase();
      if (lower.endsWith('.zip') && lower.contains('client') && lower.contains('windows')) {
        return asset;
      }
    }
    for (final ReleaseAsset asset in assets) {
      final String lower = asset.name.toLowerCase();
      if (lower.endsWith('.zip') && lower.contains('windows') && !lower.contains('server')) {
        return asset;
      }
    }
    return null;
  }

  return null;
}

/// 基于 GitHub Releases 的软件内更新检测与下载服务。
class UpdateService {
  UpdateService({
    Dio? dio,
    this.repo = kGithubRepo,
    this.currentVersion = kAppVersion,
    this._platform,
    AndroidSaver? androidSaver,
  })  : _dio = dio ??
            Dio(
              BaseOptions(
                connectTimeout: const Duration(seconds: 15),
                receiveTimeout: const Duration(minutes: 5),
              ),
            ),
        _androidSaver = androidSaver ?? const AndroidSaver();

  final Dio _dio;
  final String repo;
  final String currentVersion;
  final TargetPlatform? _platform;
  final AndroidSaver _androidSaver;

  TargetPlatform get _effectivePlatform => _platform ?? defaultTargetPlatform;

  String get latestReleaseApiUrl => 'https://api.github.com/repos/$repo/releases/latest';

  /// 查询 GitHub Releases 最新正式发行版，并匹配当前平台安装包。
  Future<UpdateCheckResult> checkForUpdate({CancelToken? cancelToken}) async {
    try {
      final Response<dynamic> response = await _dio.get<dynamic>(
        latestReleaseApiUrl,
        cancelToken: cancelToken,
        options: Options(
          headers: <String, String>{
            'Accept': 'application/vnd.github+json',
            'User-Agent': 'NutVault-Client/$currentVersion',
          },
        ),
      );
      final Object? data = response.data;
      if (data is! Map<String, dynamic>) {
        throw const UpdateException('更新源返回格式异常');
      }
      final AppReleaseInfo release = AppReleaseInfo.fromJson(data);
      if (release.tagName.isEmpty) {
        throw const UpdateException('未获取到有效的发行版本号');
      }
      final bool hasUpdate = compareVersions(release.version, currentVersion) > 0;
      final ReleaseAsset? asset = selectAssetForPlatform(release.assets, _effectivePlatform);
      return UpdateCheckResult(
        currentVersion: currentVersion,
        release: release,
        hasUpdate: hasUpdate,
        asset: asset,
      );
    } on DioException catch (err) {
      if (CancelToken.isCancel(err)) {
        throw const UpdateException('已取消检查更新');
      }
      final int? status = err.response?.statusCode;
      if (status == 404) {
        throw const UpdateException('当前仓库尚未发布正式版本');
      }
      if (status == 403 || status == 429) {
        throw const UpdateException('GitHub 接口请求受限，请稍后再试');
      }
      throw UpdateException('检查更新失败：${err.message ?? '网络异常'}');
    }
  }

  /// 下载更新安装包到本地。
  ///
  /// - Android：先下到临时目录，再通过 [AndroidSaver] 写入公共「下载」目录。
  /// - Windows：先弹出系统保存对话框让用户指定路径；用户取消时返回 `null`。
  /// - 测试或指定 [savePath] 时直接写入该路径。
  Future<String?> downloadAsset(
    ReleaseAsset asset, {
    String? savePath,
    ProgressCallback? onProgress,
    CancelToken? cancelToken,
  }) async {
    try {
      if (savePath != null) {
        await _dio.download(
          asset.downloadUrl,
          savePath,
          onReceiveProgress: onProgress,
          cancelToken: cancelToken,
          options: Options(headers: <String, String>{'User-Agent': 'NutVault-Client/$currentVersion'}),
        );
        return savePath;
      }

      if (_effectivePlatform == TargetPlatform.android) {
        final Directory tempDir = await getTemporaryDirectory();
        final String tempPath = '${tempDir.path}${Platform.pathSeparator}${asset.name}';
        try {
          await _dio.download(
            asset.downloadUrl,
            tempPath,
            onReceiveProgress: onProgress,
            cancelToken: cancelToken,
            options: Options(headers: <String, String>{'User-Agent': 'NutVault-Client/$currentVersion'}),
          );
          final String location = await _androidSaver.saveToDownloads(
            sourcePath: tempPath,
            fileName: asset.name,
            mime: 'application/vnd.android.package-archive',
          );
          return location;
        } finally {
          final File tempFile = File(tempPath);
          if (await tempFile.exists()) {
            try {
              await tempFile.delete();
            } on Object {
              // 清理临时文件失败不影响已保存的安装包提示。
            }
          }
        }
      }

      final FileSaveLocation? location = await getSaveLocation(
        suggestedName: asset.name,
      );
      final String? picked = location?.path;
      if (picked == null || picked.isEmpty) return null;

      await _dio.download(
        asset.downloadUrl,
        picked,
        onReceiveProgress: onProgress,
        cancelToken: cancelToken,
        options: Options(headers: <String, String>{'User-Agent': 'NutVault-Client/$currentVersion'}),
      );
      return picked;
    } on DioException catch (err) {
      if (CancelToken.isCancel(err)) {
        return null;
      }
      throw UpdateException('下载更新失败：${err.message ?? '网络异常'}');
    } on Object catch (err) {
      if (err is UpdateException) rethrow;
      throw UpdateException('保存更新包失败：$err');
    }
  }
}
