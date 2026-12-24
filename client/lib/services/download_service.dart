import 'package:dio/dio.dart';
import 'package:flutter/services.dart';

import '../models/resource.dart';
import 'api_service.dart';
import 'download_stub.dart'
    if (dart.library.io) 'download_io.dart' as platform;
import 'local_saved_service.dart';

/// 用户取消了保存。
class DownloadCanceledException implements Exception {
  const DownloadCanceledException();

  @override
  String toString() => '已取消下载';
}

/// 下载落位方式（决策 59）。
enum DownloadTarget {
  /// 默认位置：应用私有目录（不公开），可在首页与设置「本地已保存」中管理与导出。
  defaultLocation,

  /// 由用户指定位置（系统文件选择器 / 另存为）。
  chooseLocation,
}

/// 下载结果。
class DownloadResult {
  const DownloadResult({
    required this.bytes,
    this.path,
    this.browserDownload = false,
    this.savedPrivate = false,
  });

  /// 写入的字节数。
  final int bytes;

  /// 落位位置；浏览器下载时为 null。
  final String? path;

  /// 是否由浏览器接管下载。
  final bool browserDownload;

  /// 是否已保存到应用私有目录。
  final bool savedPrivate;
}

/// 已下载到本地的临时文件。
class TempFile {
  const TempFile({required this.path, required this.bytes});

  final String path;
  final int bytes;
}

/// 各平台的落位能力，抽出来便于替换与测试。
abstract class DownloadPlatform {
  /// 是否由浏览器接管下载。
  bool get isBrowser;

  /// 桌面：下载前需要弹保存对话框。
  bool get needsPicker;

  /// 移动端：先下到临时文件，再由系统写入下载目录或用户指定位置。
  bool get usesSystemSaver;

  /// 弹保存对话框，用户取消时返回 null。
  Future<String?> pickSavePath(String suggestedName);

  /// 默认落位路径。
  Future<String> defaultSavePath(String fileName);

  /// 流式下载到指定路径，返回写入字节数。
  Future<int> fetchToFile(
    Dio dio,
    String url,
    String targetPath,
    ProgressCallback? onProgress,
  );

  /// 交给浏览器下载。
  Future<void> saveInBrowser(String fileName, String mime, Uint8List bytes);

  /// 下载到临时文件。
  Future<TempFile> downloadToTemp(
    Dio dio,
    String url,
    String fileName,
    ProgressCallback? onProgress, {
    CancelToken? cancelToken,
  });

  /// 把临时文件写入最终位置；用户取消返回 null。
  Future<String?> saveTempFile(
    TempFile temp, {
    required String fileName,
    required String mime,
    required bool chooseLocation,
  });

  /// 清理临时文件。
  Future<void> deleteTemp(String path);
}

/// 使用条件导入的系统实现。
class SystemDownloadPlatform implements DownloadPlatform {
  const SystemDownloadPlatform();

  @override
  bool get isBrowser => platform.isBrowser;

  @override
  bool get needsPicker => platform.needsPicker;

  @override
  bool get usesSystemSaver => platform.usesSystemSaver;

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

  @override
  Future<TempFile> downloadToTemp(
    Dio dio,
    String url,
    String fileName,
    ProgressCallback? onProgress, {
    CancelToken? cancelToken,
  }) {
    return platform.downloadToTemp(dio, url, fileName, onProgress, cancelToken: cancelToken);
  }

  @override
  Future<String?> saveTempFile(
    TempFile temp, {
    required String fileName,
    required String mime,
    required bool chooseLocation,
  }) {
    return platform.saveTempFile(
      temp,
      fileName: fileName,
      mime: mime,
      chooseLocation: chooseLocation,
    );
  }

  @override
  Future<void> deleteTemp(String path) => platform.deleteTemp(path);
}

/// 下载到本地。
class DownloadService {
  DownloadService(
    this._api, {
    DownloadPlatform? platform,
    LocalSavedService? localSaved,
  })  : _platform = platform ?? const SystemDownloadPlatform(),
        _hasCustomPlatform = platform != null,
        _localSaved = localSaved ?? const LocalSavedService();

  final ApiService _api;
  final DownloadPlatform _platform;
  final bool _hasCustomPlatform;
  final LocalSavedService _localSaved;

  /// 是否可以让用户选择保存位置（桌面与移动端均支持默认私有目录或另存为）。
  bool get offersLocationChoice => !_platform.isBrowser;

  /// 下载指定资源，[onProgress] 用于界面进度。
  Future<DownloadResult> save(
    Resource resource, {
    DownloadTarget target = DownloadTarget.defaultLocation,
    ProgressCallback? onProgress,
    CancelToken? cancelToken,
  }) async {
    try {
      return await _save(
        resource,
        target: target,
        onProgress: onProgress,
        cancelToken: cancelToken,
      );
    } on PlatformException catch (err) {
      throw ApiException(err.message ?? '保存失败');
    }
  }

  Future<DownloadResult> _save(
    Resource resource, {
    required DownloadTarget target,
    ProgressCallback? onProgress,
    CancelToken? cancelToken,
  }) async {
    final String name = resource.name;
    final String path = '/api/resources/${resource.id}/file';

    if (_platform.isBrowser) {
      final Response<List<int>> response = await _api.dio.get<List<int>>(
        path,
        options: Options(responseType: ResponseType.bytes),
        onReceiveProgress: onProgress,
        cancelToken: cancelToken,
      );
      final Uint8List bytes = Uint8List.fromList(response.data ?? const <int>[]);
      await _platform.saveInBrowser(name, mimeOf(name), bytes);
      return DownloadResult(bytes: bytes.length, browserDownload: true);
    }

    // 默认落入应用私有目录，不暴露在公共下载目录或相册；注入自定义 platform 的单元测试走原契约。
    if (!_hasCustomPlatform && target == DownloadTarget.defaultLocation && _localSaved.isSupported) {
      final SavedResource saved = await _localSaved.saveFromNetwork(
        dio: _api.dio,
        url: path,
        resource: resource,
        mime: mimeOf(name),
        onProgress: onProgress,
        cancelToken: cancelToken,
      );
      return DownloadResult(bytes: saved.size, path: '本地已保存', savedPrivate: true);
    }

    // 移动端：先下到临时文件，再交由系统写入最终位置。
    if (_platform.usesSystemSaver) {
      final TempFile temp = await _platform.downloadToTemp(
        _api.dio,
        path,
        name,
        onProgress,
        cancelToken: cancelToken,
      );
      try {
        final String? location = await _platform.saveTempFile(
          temp,
          fileName: name,
          mime: mimeOf(name),
          chooseLocation: target == DownloadTarget.chooseLocation,
        );
        if (location == null) throw const DownloadCanceledException();
        return DownloadResult(bytes: temp.bytes, path: location);
      } finally {
        await _platform.deleteTemp(temp.path);
      }
    }

    // 桌面：弹保存对话框后流式写入。
    String? picked;
    if (_platform.needsPicker) {
      picked = await _platform.pickSavePath(name);
      if (picked == null) throw const DownloadCanceledException();
    }

    final String finalPath = picked ?? await _platform.defaultSavePath(name);
    final int written = await _platform.fetchToFile(_api.dio, path, finalPath, onProgress);
    return DownloadResult(bytes: written, path: finalPath);
  }
}

/// 由扩展名推断 MIME，用于浏览器下载与系统落位时给文件一个类型。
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
