import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';

import '../core/constants.dart';
import 'android_saver.dart';
import 'download_io.dart' show uniqueFilePath;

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

  AppReleaseInfo copyWith({String? body}) {
    return AppReleaseInfo(
      tagName: tagName,
      name: name,
      body: body ?? this.body,
      htmlUrl: htmlUrl,
      publishedAt: publishedAt,
      assets: assets,
    );
  }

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
    this.checksumAsset,
  });

  final String currentVersion;
  final AppReleaseInfo release;
  final bool hasUpdate;

  /// 匹配当前平台的可下载产物（Android 为 `-android-universal.apk` / `.apk`，Windows 为 `-windows-x64.zip` / `-windows.zip`）。
  final ReleaseAsset? asset;

  /// 配套的 SHA-256 校验文件（如 `SHA256SUMS.txt` 或 `<asset>.sha256`）。
  final ReleaseAsset? checksumAsset;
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

/// 从 `CHANGELOG.md` 中提取指定版本的小节内容（不含 `## vX.Y.Z` 标题行）。
///
/// 兼容 `## v1.2.3`、`## 1.2.3`、`## [v1.2.3]`、`## [1.2.3] - 2026-12-24` 等常见标题格式。
/// 未找到匹配版本时返回空字符串。
String extractChangelogSection(String markdown, String version) {
  final String target = normalizeVersion(version);
  if (target.isEmpty) return '';

  final List<String> lines = const LineSplitter().convert(markdown);
  final RegExp headingPattern = RegExp(r'^##\s+\[?v?([^\]\s]+)\]?');
  int startIndex = -1;
  int endIndex = lines.length;

  for (int i = 0; i < lines.length; i++) {
    final String trimmed = lines[i].trim();
    if (!trimmed.startsWith('## ')) continue;
    if (startIndex >= 0) {
      endIndex = i;
      break;
    }
    final RegExpMatch? match = headingPattern.firstMatch(trimmed);
    if (match != null && normalizeVersion(match.group(1) ?? '') == target) {
      startIndex = i + 1;
    }
  }

  if (startIndex < 0) return '';
  return lines.sublist(startIndex, endIndex).join('\n').trim();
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
/// - Android：`nutvault-client-<ver>-android-universal.apk`（兼容旧版 `.apk`）
/// - Windows：`nutvault-client-<ver>-windows-x64.zip`（兼容旧版 `-windows.zip`）
ReleaseAsset? selectAssetForPlatform(List<ReleaseAsset> assets, TargetPlatform platform) {
  if (platform == TargetPlatform.android) {
    for (final ReleaseAsset asset in assets) {
      final String lower = asset.name.toLowerCase();
      if (lower.endsWith('-android-universal.apk') && lower.contains('nutvault-client')) {
        return asset;
      }
    }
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
      if (lower.endsWith('-windows-x64.zip') && lower.contains('client')) {
        return asset;
      }
    }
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

/// 从 Release 产物列表中查找对应的 SHA-256 校验文件。
///
/// 优先匹配同名 `<assetName>.sha256`，否则匹配统一的 `SHA256SUMS.txt`。
ReleaseAsset? selectChecksumAsset(List<ReleaseAsset> assets, String targetAssetName) {
  final String exact = '$targetAssetName.sha256'.toLowerCase();
  for (final ReleaseAsset asset in assets) {
    if (asset.name.toLowerCase() == exact) return asset;
  }
  for (final ReleaseAsset asset in assets) {
    final String lower = asset.name.toLowerCase();
    if (lower == 'sha256sums.txt' || lower == 'sha256sums') return asset;
  }
  return null;
}

/// 从 Release 产物列表中查找随版本上传的 `CHANGELOG.md` 文件。
ReleaseAsset? selectChangelogAsset(List<ReleaseAsset> assets) {
  for (final ReleaseAsset asset in assets) {
    if (asset.name.toLowerCase() == 'changelog.md') return asset;
  }
  return null;
}

/// 从 `sha256sum` 输出文本中解析指定文件名的期望摘要（小写 64 位十六进制）。
String? parseSha256ForAsset(String content, String fileName) {
  final String targetLower = fileName.trim().toLowerCase();
  for (final String rawLine in const LineSplitter().convert(content)) {
    final String line = rawLine.trim();
    if (line.isEmpty) continue;
    final List<String> tokens = line.split(RegExp(r'\s+'));
    if (tokens.isEmpty) continue;
    final String digest = tokens[0].toLowerCase();
    if (!RegExp(r'^[0-9a-f]{64}$').hasMatch(digest)) continue;
    if (tokens.length == 1) return digest;
    String entryName = tokens.sublist(1).join(' ');
    if (entryName.startsWith('*')) entryName = entryName.substring(1);
    if (entryName.startsWith('./')) entryName = entryName.substring(2);
    final int lastSlash = entryName.lastIndexOf('/');
    final String baseName = lastSlash >= 0 ? entryName.substring(lastSlash + 1) : entryName;
    if (entryName.toLowerCase() == targetLower || baseName.toLowerCase() == targetLower) {
      return digest;
    }
  }
  return null;
}

/// 流式计算本地文件的 SHA-256 摘要，避免大安装包占用过多内存。
Future<String> computeFileSha256(String filePath) async {
  final Digest digest = await sha256.bind(File(filePath).openRead()).first;
  return digest.toString().toLowerCase();
}

/// 唤起系统文件管理器并定位到已下载的安装包。
Future<bool> openDownloadedLocation(String savedPath, {AndroidSaver? androidSaver}) async {
  if (defaultTargetPlatform == TargetPlatform.android) {
    final AndroidSaver saver = androidSaver ?? const AndroidSaver();
    return saver.openDownloads();
  }

  try {
    if (defaultTargetPlatform == TargetPlatform.windows) {
      final File file = File(savedPath);
      if (file.existsSync()) {
        await Process.start('explorer.exe', <String>['/select,', savedPath]);
        return true;
      }
      final Directory parent = file.parent;
      if (parent.existsSync()) {
        await Process.start('explorer.exe', <String>[parent.path]);
        return true;
      }
      return false;
    }
    if (defaultTargetPlatform == TargetPlatform.macOS) {
      final File file = File(savedPath);
      if (file.existsSync()) {
        await Process.start('open', <String>['-R', savedPath]);
        return true;
      }
      await Process.start('open', <String>[file.parent.path]);
      return true;
    }
    if (defaultTargetPlatform == TargetPlatform.linux) {
      await Process.start('xdg-open', <String>[File(savedPath).parent.path]);
      return true;
    }
  } on Object {
    return false;
  }
  return false;
}

/// 基于 GitHub Releases 的软件内更新检测、校验与下载服务。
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

  static const String _tempPrefix = 'nv-update-';

  TargetPlatform get _effectivePlatform => _platform ?? defaultTargetPlatform;

  String get latestReleaseApiUrl => 'https://api.github.com/repos/$repo/releases/latest';

  /// 当 Release 正文为空时，尝试从随版本上传的 `CHANGELOG.md` 产物中提取对应版本说明。
  Future<String> _fetchChangelogFromAsset(
    AppReleaseInfo release, {
    CancelToken? cancelToken,
  }) async {
    final ReleaseAsset? changelogAsset = selectChangelogAsset(release.assets);
    if (changelogAsset == null) return '';
    try {
      final Response<String> response = await _dio.get<String>(
        changelogAsset.downloadUrl,
        cancelToken: cancelToken,
        options: Options(
          responseType: ResponseType.plain,
          sendTimeout: const Duration(seconds: 4),
          receiveTimeout: const Duration(seconds: 6),
          headers: <String, String>{'User-Agent': 'NutVault-Client/$currentVersion'},
        ),
      );
      final String? raw = response.data;
      if (raw == null || raw.trim().isEmpty) return '';
      return extractChangelogSection(raw, release.version);
    } on DioException catch (err) {
      if (CancelToken.isCancel(err)) rethrow;
      return '';
    } on Object {
      return '';
    }
  }

  /// 查询 GitHub Releases 最新正式发行版，并匹配当前平台安装包与校验文件。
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
      AppReleaseInfo release = AppReleaseInfo.fromJson(data);
      if (release.tagName.isEmpty) {
        throw const UpdateException('未获取到有效的发行版本号');
      }
      if (release.body.trim().isEmpty) {
        final String fallbackNotes = await _fetchChangelogFromAsset(release, cancelToken: cancelToken);
        if (fallbackNotes.isNotEmpty) {
          release = release.copyWith(body: fallbackNotes);
        }
      }
      final bool hasUpdate = compareVersions(release.version, currentVersion) > 0;
      final ReleaseAsset? asset = selectAssetForPlatform(release.assets, _effectivePlatform);
      final ReleaseAsset? checksumAsset =
          asset == null ? null : selectChecksumAsset(release.assets, asset.name);
      return UpdateCheckResult(
        currentVersion: currentVersion,
        release: release,
        hasUpdate: hasUpdate,
        asset: asset,
        checksumAsset: checksumAsset,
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

  /// 获取期望的 SHA-256 摘要；没有校验文件或无法解析时返回 null。
  Future<String?> _fetchExpectedSha256(
    ReleaseAsset checksumAsset,
    String targetAssetName, {
    CancelToken? cancelToken,
  }) async {
    try {
      final Response<String> response = await _dio.get<String>(
        checksumAsset.downloadUrl,
        cancelToken: cancelToken,
        options: Options(
          responseType: ResponseType.plain,
          headers: <String, String>{'User-Agent': 'NutVault-Client/$currentVersion'},
        ),
      );
      final String? content = response.data;
      if (content == null || content.isEmpty) return null;
      return parseSha256ForAsset(content, targetAssetName);
    } on DioException catch (err) {
      if (CancelToken.isCancel(err)) rethrow;
      return null;
    } on Object {
      return null;
    }
  }

  /// 校验已下载文件的完整性（优先 SHA-256，其次校验文件大小）。
  Future<void> _verifyDownloadedFile(
    String filePath,
    ReleaseAsset asset, {
    String? expectedSha256,
    ReleaseAsset? checksumAsset,
    CancelToken? cancelToken,
  }) async {
    final File file = File(filePath);
    if (!await file.exists()) {
      throw const UpdateException('下载文件丢失，请重新下载');
    }
    final int actualSize = await file.length();
    if (actualSize <= 0) {
      throw const UpdateException('下载文件为空，请重新下载');
    }
    if (asset.size > 0 && actualSize != asset.size) {
      throw UpdateException('安装包大小不完整（$actualSize / ${asset.size} 字节），请重新下载');
    }

    String? expected = expectedSha256?.trim().toLowerCase();
    if (expected == null && checksumAsset != null) {
      expected = await _fetchExpectedSha256(
        checksumAsset,
        asset.name,
        cancelToken: cancelToken,
      );
    }
    if (expected != null && expected.isNotEmpty) {
      final String actualHash = await computeFileSha256(filePath);
      if (actualHash != expected) {
        throw const UpdateException('安装包完整性校验失败（SHA-256 不匹配），已自动清理');
      }
    }
  }

  /// 下载更新安装包到本地 `Download` 目录并完成完整性校验。
  ///
  /// 写入临时 `.part` 文件后再校验并落位，取消、失败或校验不通过时会删除残留文件。
  Future<String?> downloadAsset(
    ReleaseAsset asset, {
    String? savePath,
    ReleaseAsset? checksumAsset,
    String? expectedSha256,
    ProgressCallback? onProgress,
    CancelToken? cancelToken,
  }) async {
    String? partPath;
    try {
      if (savePath != null) {
        partPath = '$savePath.part';
        await _dio.download(
          asset.downloadUrl,
          partPath,
          onReceiveProgress: onProgress,
          cancelToken: cancelToken,
          deleteOnError: true,
          options: Options(headers: <String, String>{'User-Agent': 'NutVault-Client/$currentVersion'}),
        );
        await _verifyDownloadedFile(
          partPath,
          asset,
          expectedSha256: expectedSha256,
          checksumAsset: checksumAsset,
          cancelToken: cancelToken,
        );
        final File target = File(savePath);
        if (await target.exists()) await target.delete();
        await File(partPath).rename(savePath);
        partPath = null;
        return savePath;
      }

      if (_effectivePlatform == TargetPlatform.android) {
        final Directory tempDir = await getTemporaryDirectory();
        partPath = '${tempDir.path}${Platform.pathSeparator}$_tempPrefix${DateTime.now().microsecondsSinceEpoch}-${asset.name}.part';
        await _dio.download(
          asset.downloadUrl,
          partPath,
          onReceiveProgress: onProgress,
          cancelToken: cancelToken,
          deleteOnError: true,
          options: Options(headers: <String, String>{'User-Agent': 'NutVault-Client/$currentVersion'}),
        );
        await _verifyDownloadedFile(
          partPath,
          asset,
          expectedSha256: expectedSha256,
          checksumAsset: checksumAsset,
          cancelToken: cancelToken,
        );
        final String location = await _androidSaver.saveToDownloads(
          sourcePath: partPath,
          fileName: asset.name,
          mime: 'application/vnd.android.package-archive',
        );
        return location;
      }

      // 桌面端默认直接下载到系统「下载」目录，避免弹出阻塞式保存对话框。
      Directory? downloadsDir;
      try {
        downloadsDir = await getDownloadsDirectory();
      } on Object {
        downloadsDir = null;
      }
      downloadsDir ??= await getApplicationDocumentsDirectory();
      final String targetPath = uniqueFilePath(downloadsDir.path, asset.name);
      partPath = '$targetPath.part';

      await _dio.download(
        asset.downloadUrl,
        partPath,
        onReceiveProgress: onProgress,
        cancelToken: cancelToken,
        deleteOnError: true,
        options: Options(headers: <String, String>{'User-Agent': 'NutVault-Client/$currentVersion'}),
      );
      await _verifyDownloadedFile(
        partPath,
        asset,
        expectedSha256: expectedSha256,
        checksumAsset: checksumAsset,
        cancelToken: cancelToken,
      );
      await File(partPath).rename(targetPath);
      partPath = null;
      return targetPath;
    } on DioException catch (err) {
      if (CancelToken.isCancel(err)) {
        return null;
      }
      throw UpdateException('下载更新失败：${err.message ?? '网络异常'}');
    } on Object catch (err) {
      if (err is UpdateException) rethrow;
      throw UpdateException('保存更新包失败：$err');
    } finally {
      if (partPath != null) {
        await _safeDelete(partPath);
      }
    }
  }

  /// 清理应用临时目录与下载目录中残留的 `nv-update-*.part` 文件。
  Future<void> cleanupResidualFiles() async {
    try {
      final Directory tempDir = await getTemporaryDirectory();
      if (await tempDir.exists()) {
        await for (final FileSystemEntity entity in tempDir.list(followLinks: false)) {
          if (entity is File) {
            final String name = entity.uri.pathSegments.last;
            if (name.startsWith(_tempPrefix) && name.endsWith('.part')) {
              await _safeDelete(entity.path);
            }
          }
        }
      }
    } on Object {
      // 清理失败不影响正常启动与更新。
    }
  }

  Future<void> _safeDelete(String path) async {
    final File file = File(path);
    if (!await file.exists()) return;
    try {
      await file.delete();
    } on Object {
      // 删除临时残留失败时不覆盖原始错误。
    }
  }
}
