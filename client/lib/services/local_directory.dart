import 'package:dio/dio.dart';

import 'local_directory_stub.dart'
    if (dart.library.io) 'local_directory_io.dart'
    if (dart.library.js_interop) 'local_directory_web.dart' as platform;

/// 上传源目录中的一个文件。
class LocalUploadEntry {
  const LocalUploadEntry({
    required this.name,
    required this.relativePath,
    required this.path,
    required this.size,
  });

  /// 文件名。
  final String name;

  /// 相对所选目录的路径，段之间用 `/` 分隔，不含前导斜杠。
  final String relativePath;

  /// 本地可读路径，上传队列按它分片读取。
  final String path;

  /// 字节数；空文件不上传（服务端拒绝 0 字节）。
  final int size;
}

/// 用户选中的本地目录，作为上传源。
abstract class UploadDirectory {
  /// 目录名，用作服务端的目标子目录名。
  String get name;

  /// 展示给用户的位置描述。
  String get label;

  /// 列出目录内的全部非空文件，保留相对结构。
  Future<List<LocalUploadEntry>> listFiles();
}

/// 用户选中的本地目录，作为下载目标。
abstract class DownloadDirectory {
  /// 展示给用户的位置描述。
  String get label;

  /// 把 [url] 指向的资源写入目录，返回落位位置。
  ///
  /// [relativeDir] 是相对所选目录的子目录，段之间用 `/` 分隔，空串表示直接写入根。
  /// 同名文件应自动改名，不覆盖已有文件。
  Future<String> saveFile({
    required Dio dio,
    required String url,
    required String fileName,
    required String relativeDir,
    required String mime,
    ProgressCallback? onProgress,
    CancelToken? cancelToken,
  });
}

/// 当前平台是否支持选择目录上传与下载。
///
/// iOS 的目录选择器不可用（file_selector 未实现 getDirectoryPath），Web 不需要。
bool get supportsDirectoryTransfer => platform.supportsDirectoryTransfer;

/// 选择上传源目录；用户取消返回 null。
Future<UploadDirectory?> pickUploadDirectory() => platform.pickUploadDirectory();

/// 选择下载目标目录；用户取消返回 null。
Future<DownloadDirectory?> pickDownloadDirectory() => platform.pickDownloadDirectory();
