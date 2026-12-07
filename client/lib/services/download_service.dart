import 'dart:typed_data';

import 'package:dio/dio.dart';

import '../models/resource.dart';
import 'api_service.dart';
import 'download_stub.dart'
    if (dart.library.io) 'download_io.dart'
    if (dart.library.js_interop) 'download_web.dart' as platform;

/// 用户取消了保存对话框。
class DownloadCanceledException implements Exception {
  const DownloadCanceledException();

  @override
  String toString() => '已取消下载';
}

/// 下载结果。
class DownloadResult {
  const DownloadResult({required this.bytes, this.path, this.browserDownload = false});

  /// 写入的字节数。
  final int bytes;

  /// 落位路径；浏览器下载时为 null。
  final String? path;

  /// 是否由浏览器接管下载。
  final bool browserDownload;
}

/// 各平台的落位能力，抽出来便于替换与测试（决策 59）。
abstract class DownloadPlatform {
  /// 是否由浏览器接管下载。
  bool get isBrowser;

  /// 是否需要弹保存对话框：桌面为 true，移动端为 false。
  bool get needsPicker;

  /// 弹保存对话框，用户取消时返回 null。
  Future<String?> pickSavePath(String suggestedName);

  /// 移动端的默认落位路径。
  Future<String> defaultSavePath(String fileName);

  /// 流式下载到文件，返回写入字节数。
  Future<int> fetchToFile(
    Dio dio,
    String url,
    String targetPath,
    ProgressCallback? onProgress,
  );

  /// 交给浏览器下载。
  Future<void> saveInBrowser(String fileName, String mime, Uint8List bytes);
}

/// 使用条件导入的系统实现。
class SystemDownloadPlatform implements DownloadPlatform {
  const SystemDownloadPlatform();

  @override
  bool get isBrowser => platform.isBrowser;

  @override
  bool get needsPicker => platform.needsPicker;

  @override
  Future<String?> pickSavePath(String suggestedName) => platform.pickSavePath(suggestedName);

  @override
  Future<String> defaultSavePath(String fileName) => platform.defaultSavePath(fileName);

  @override
  Future<int> fetchToFile(
    Dio dio,
    String url,
    String targetPath,
    ProgressCallback? onProgress,
  ) {
    return platform.fetchToFile(dio, url, targetPath, onProgress);
  }

  @override
  Future<void> saveInBrowser(String fileName, String mime, Uint8List bytes) {
    return platform.saveInBrowser(fileName, mime, bytes);
  }
}

/// 下载到本地。
///
/// Web 交给浏览器下载；桌面弹出保存对话框；移动端落到系统下载目录。
class DownloadService {
  DownloadService(this._api, {DownloadPlatform? platform})
      : _platform = platform ?? const SystemDownloadPlatform();

  final ApiService _api;
  final DownloadPlatform _platform;

  /// 下载指定资源，[onProgress] 用于界面进度。
  Future<DownloadResult> save(
    Resource resource, {
    ProgressCallback? onProgress,
  }) async {
    final String name = resource.name;
    final String path = '/api/resources/${resource.id}/file';

    if (_platform.isBrowser) {
      final Response<List<int>> response = await _api.dio.get<List<int>>(
        path,
        options: Options(responseType: ResponseType.bytes),
        onReceiveProgress: onProgress,
      );
      final Uint8List bytes = Uint8List.fromList(response.data ?? const <int>[]);
      await _platform.saveInBrowser(name, mimeOf(name), bytes);
      return DownloadResult(bytes: bytes.length, browserDownload: true);
    }

    // 桌面弹保存对话框；移动端直接落到系统下载目录。
    String? picked;
    if (_platform.needsPicker) {
      picked = await _platform.pickSavePath(name);
      if (picked == null) throw const DownloadCanceledException();
    }

    final String target = picked ?? await _platform.defaultSavePath(name);
    final int written = await _platform.fetchToFile(_api.dio, path, target, onProgress);
    return DownloadResult(bytes: written, path: target);
  }
}

/// 由扩展名推断 MIME，用于浏览器下载时给文件一个类型。
String mimeOf(String name) {
  final int dot = name.lastIndexOf('.');
  final String ext = dot >= 0 ? name.substring(dot + 1).toLowerCase() : '';
  return switch (ext) {
    'png' => 'image/png',
    'jpg' || 'jpeg' => 'image/jpeg',
    'gif' => 'image/gif',
    'webp' => 'image/webp',
    'svg' => 'image/svg+xml',
    'mp4' => 'video/mp4',
    'webm' => 'video/webm',
    'pdf' => 'application/pdf',
    'txt' || 'md' || 'log' => 'text/plain',
    'json' => 'application/json',
    'zip' => 'application/zip',
    '7z' => 'application/x-7z-compressed',
    'rar' => 'application/vnd.rar',
    _ => 'application/octet-stream',
  };
}
