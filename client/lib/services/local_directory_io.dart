import 'dart:io';

import 'package:dio/dio.dart';
import 'package:file_selector/file_selector.dart';
import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';

import 'android_directory.dart';
import 'download_io.dart' show uniqueFilePath;
import 'local_directory.dart';

/// iOS 没有可用的目录选择器（file_selector 未实现 getDirectoryPath），其余 io 平台都支持。
bool get supportsDirectoryTransfer => defaultTargetPlatform != TargetPlatform.iOS;

Future<UploadDirectory?> pickUploadDirectory() async {
  if (defaultTargetPlatform == TargetPlatform.iOS) {
    throw UnsupportedError('iOS 不支持选择文件夹');
  }
  if (defaultTargetPlatform == TargetPlatform.android) {
    return AndroidUploadDirectory.pick();
  }

  final String? path = await getDirectoryPath();
  if (path == null || path.isEmpty) return null;
  return FileSystemUploadDirectory(path);
}

Future<DownloadDirectory?> pickDownloadDirectory() async {
  if (defaultTargetPlatform == TargetPlatform.iOS) {
    throw UnsupportedError('iOS 不支持选择保存目录');
  }
  if (defaultTargetPlatform == TargetPlatform.android) {
    return AndroidDownloadDirectory.pick();
  }

  final String? path = await getDirectoryPath(canCreateDirectories: true);
  if (path == null || path.isEmpty) return null;
  return FileSystemDownloadDirectory(path);
}

/// 扫描本地目录，返回其中所有非空文件，保留相对结构。
///
/// 空文件跳过：服务端拒绝 0 字节上传（见 docs/API.md「POST /api/uploads」）。
/// 不跟随符号链接，避免读到目录外的文件。
Future<List<LocalUploadEntry>> scanLocalDirectory(String root) async {
  final List<LocalUploadEntry> entries = <LocalUploadEntry>[];
  final Directory dir = Directory(root);
  if (!dir.existsSync()) return entries;

  await for (final FileSystemEntity entity in dir.list(recursive: true, followLinks: false)) {
    if (entity is! File) continue;

    int size;
    try {
      size = await entity.length();
    } on FileSystemException {
      // 读不到大小的文件无法上传，按空文件处理。
      continue;
    }
    if (size <= 0) continue;

    final String relative = relativePathOf(root, entity.path);
    entries.add(
      LocalUploadEntry(
        name: relative.split('/').last,
        relativePath: relative,
        path: entity.path,
        size: size,
      ),
    );
  }
  return entries;
}

/// 计算 [child] 相对 [root] 的路径，段之间用 `/` 分隔。
String relativePathOf(String root, String child) {
  String normalizedRoot = root.replaceAll(r'\', '/');
  if (!normalizedRoot.endsWith('/')) normalizedRoot = '$normalizedRoot/';
  final String normalizedChild = child.replaceAll(r'\', '/');
  if (!normalizedChild.startsWith(normalizedRoot)) return normalizedChild;
  return normalizedChild.substring(normalizedRoot.length);
}

/// 目录名，末尾的分隔符先去掉。
String directoryNameOf(String path) {
  final String normalized = path.replaceAll(r'\', '/');
  final String trimmed = normalized.endsWith('/')
      ? normalized.substring(0, normalized.length - 1)
      : normalized;
  final int index = trimmed.lastIndexOf('/');
  return index < 0 ? trimmed : trimmed.substring(index + 1);
}

/// 桌面端的上传源：直接按路径读取。
class FileSystemUploadDirectory implements UploadDirectory {
  const FileSystemUploadDirectory(this.root);

  final String root;

  @override
  String get name => directoryNameOf(root);

  @override
  String get label => root;

  @override
  Future<List<LocalUploadEntry>> listFiles() => scanLocalDirectory(root);
}

/// 桌面端的下载目标：按路径建目录并流式写入，同名文件自动改名。
class FileSystemDownloadDirectory implements DownloadDirectory {
  const FileSystemDownloadDirectory(this.root);

  final String root;

  @override
  String get label => root;

  @override
  Future<String> saveFile({
    required Dio dio,
    required String url,
    required String fileName,
    required String relativeDir,
    required String mime,
    ProgressCallback? onProgress,
    CancelToken? cancelToken,
  }) async {
    final String dirPath = _join(root, relativeDir);
    await Directory(dirPath).create(recursive: true);
    final String target = uniqueFilePath(dirPath, fileName);
    await dio.download(
      url,
      target,
      onReceiveProgress: onProgress,
      cancelToken: cancelToken,
      deleteOnError: true,
    );
    return target;
  }
}

/// Android 的上传源：先把授权目录树复制进应用缓存，再按路径扫描。
///
/// SAF 目录树不能按路径分片读取，复制一份后复用既有上传管线；缓存目录由系统回收。
class AndroidUploadDirectory implements UploadDirectory {
  const AndroidUploadDirectory._(this._treeUri, this._name);

  final String _treeUri;
  final String _name;

  static Future<AndroidUploadDirectory?> pick() async {
    final String? uri = await AndroidDirectory.pickTree();
    if (uri == null) return null;
    return AndroidUploadDirectory._(uri, _nameOfTree(uri));
  }

  @override
  String get name => _name;

  @override
  String get label => '所选目录';

  @override
  Future<List<LocalUploadEntry>> listFiles() async {
    final Directory cache = await getTemporaryDirectory();
    final Directory dest = Directory(
      '${cache.path}${Platform.pathSeparator}nv-tree-${DateTime.now().microsecondsSinceEpoch}',
    );
    await dest.create(recursive: true);
    await AndroidDirectory.copyTreeToCache(treeUri: _treeUri, destDir: dest.path);
    return scanLocalDirectory(dest.path);
  }

  /// 目录树 URI 形如 `content://…/tree/primary%3ADocuments%2Fphotos`，
  /// 取末段并去掉 `primary:` 前缀，得到用户看到的目录名。
  static String _nameOfTree(String uri) {
    String raw = uri;
    final int slash = raw.lastIndexOf('/');
    if (slash >= 0) raw = raw.substring(slash + 1);

    String decoded = Uri.decodeComponent(raw.replaceAll('%2F', '/'));
    final int colon = decoded.lastIndexOf(':');
    if (colon >= 0) decoded = decoded.substring(colon + 1);
    final int lastSlash = decoded.lastIndexOf('/');
    if (lastSlash >= 0) decoded = decoded.substring(lastSlash + 1);

    return decoded.isEmpty ? 'upload' : decoded;
  }
}

/// Android 的下载目标：先下到临时文件，再由原生层写入授权目录树。
class AndroidDownloadDirectory implements DownloadDirectory {
  const AndroidDownloadDirectory._(this._treeUri);

  final String _treeUri;

  static Future<AndroidDownloadDirectory?> pick() async {
    final String? uri = await AndroidDirectory.pickTree();
    if (uri == null) return null;
    return AndroidDownloadDirectory._(uri);
  }

  @override
  String get label => '所选目录';

  @override
  Future<String> saveFile({
    required Dio dio,
    required String url,
    required String fileName,
    required String relativeDir,
    required String mime,
    ProgressCallback? onProgress,
    CancelToken? cancelToken,
  }) async {
    final Directory temp = await getTemporaryDirectory();
    final String tempPath =
        '${temp.path}${Platform.pathSeparator}nv-dl-${DateTime.now().microsecondsSinceEpoch}-$fileName';
    try {
      await dio.download(
        url,
        tempPath,
        onReceiveProgress: onProgress,
        cancelToken: cancelToken,
        deleteOnError: true,
      );
      return await AndroidDirectory.saveIntoTree(
        treeUri: _treeUri,
        relativeDir: relativeDir,
        fileName: fileName,
        mime: mime,
        sourcePath: tempPath,
      );
    } finally {
      final File file = File(tempPath);
      if (file.existsSync()) {
        try {
          file.deleteSync();
        } on FileSystemException {
          // 临时目录最终由系统回收，删除失败不阻断下载。
        }
      }
    }
  }
}

String _join(String root, String relativeDir) {
  final String normalized = relativeDir.replaceAll('/', Platform.pathSeparator);
  if (normalized.isEmpty) return root;
  return '$root${Platform.pathSeparator}$normalized';
}
