import 'dart:io';

import 'package:dio/dio.dart';
import 'package:file_picker/file_picker.dart';
import 'package:file_selector/file_selector.dart';
import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';

import 'android_saver.dart';
import 'download_service.dart';

/// 是否由浏览器接管下载。io 平台恒为 false。
bool get isBrowser => false;

/// 是否为桌面端。
bool get _isDesktop {
  return switch (defaultTargetPlatform) {
    TargetPlatform.windows || TargetPlatform.macOS || TargetPlatform.linux => true,
    _ => false,
  };
}

/// 桌面端需要弹保存对话框（决策 59）。
bool get needsPicker => _isDesktop;

/// 移动端先下到临时文件，再由系统写入下载目录或用户指定位置。
bool get usesSystemSaver => !_isDesktop;

/// 弹出保存对话框，用户取消时返回 null。
///
/// 只用它取目标路径，文件内容由 dio 流式写入，避免把大文件读进内存。
Future<String?> pickSavePath(String suggestedName) async {
  if (!needsPicker) return null;
  final FileSaveLocation? location = await getSaveLocation(suggestedName: suggestedName);
  return location?.path;
}

/// 默认落位：系统下载目录，取不到时退回应用目录。
///
/// 移动端不走这里（见 [saveTempFile]），保留给桌面端兜底。
Future<String> defaultSavePath(String name) async {
  Directory? dir;
  try {
    dir = await getDownloadsDirectory();
  } on Object {
    dir = null;
  }
  dir ??= await _fallbackDir();
  return uniqueFilePath(dir.path, name);
}

Future<Directory> _fallbackDir() async {
  if (defaultTargetPlatform == TargetPlatform.android) {
    final Directory? external = await getExternalStorageDirectory();
    if (external != null) return external;
  }
  return getApplicationDocumentsDirectory();
}

/// 同名文件已存在时追加序号，避免覆盖用户已有文件。
String uniqueFilePath(String dirPath, String name) {
  String candidate = '$dirPath${Platform.pathSeparator}$name';
  if (!File(candidate).existsSync()) return candidate;

  final int dot = name.lastIndexOf('.');
  final String base = dot > 0 ? name.substring(0, dot) : name;
  final String ext = dot > 0 ? name.substring(dot) : '';

  for (int i = 1; i < 1000; i++) {
    candidate = '$dirPath${Platform.pathSeparator}$base($i)$ext';
    if (!File(candidate).existsSync()) return candidate;
  }
  return '$dirPath${Platform.pathSeparator}$base${DateTime.now().millisecondsSinceEpoch}$ext';
}

/// 流式下载到文件，返回写入字节数。失败时删除半成品。
Future<int> fetchToFile(
  Dio dio,
  String url,
  String targetPath,
  ProgressCallback? onProgress,
) async {
  final File file = File(targetPath);
  try {
    await dio.download(
      url,
      targetPath,
      onReceiveProgress: onProgress,
      deleteOnError: true,
    );
    return file.lengthSync();
  } on Object {
    if (file.existsSync()) {
      try {
        file.deleteSync();
      } on Object {
        // 删不掉时保留现场，避免掩盖原始错误。
      }
    }
    rethrow;
  }
}

/// 下载到临时目录，供移动端交给系统落位。
Future<TempFile> downloadToTemp(
  Dio dio,
  String url,
  String fileName,
  ProgressCallback? onProgress, {
  CancelToken? cancelToken,
}) async {
  final Directory dir = await getTemporaryDirectory();
  final String path =
      '${dir.path}${Platform.pathSeparator}nv-${DateTime.now().microsecondsSinceEpoch}-$fileName';

  try {
    await dio.download(
      url,
      path,
      onReceiveProgress: onProgress,
      deleteOnError: true,
      cancelToken: cancelToken,
    );
  } on Object {
    await deleteTemp(path);
    rethrow;
  }
  return TempFile(path: path, bytes: File(path).lengthSync());
}

/// 把临时文件写入最终位置；用户取消返回 null。
Future<String?> saveTempFile(
  TempFile temp, {
  required String fileName,
  required String mime,
  required bool chooseLocation,
}) async {
  if (defaultTargetPlatform == TargetPlatform.android) {
    const AndroidSaver saver = AndroidSaver();
    if (chooseLocation) {
      return saver.saveAs(sourcePath: temp.path, fileName: fileName, mime: mime);
    }
    return saver.saveToDownloads(sourcePath: temp.path, fileName: fileName, mime: mime);
  }

  // iOS：默认写应用文档目录（在「文件」App 中可见），另选位置走系统导出面板。
  if (!chooseLocation) {
    final Directory dir = await getApplicationDocumentsDirectory();
    final String target = uniqueFilePath(dir.path, fileName);
    await File(temp.path).copy(target);
    return target;
  }

  // 导出面板只接受完整字节，此处会把文件读入内存；iOS 上没有可流式写入的公开接口。
  final Uint8List bytes = await File(temp.path).readAsBytes();
  final Uri? uri = await FilePicker.saveFile(
    fileName: fileName,
    bytes: bytes,
    mimeType: mime,
    dialogTitle: '保存到',
  );
  if (uri == null) return null;
  return uri.scheme == 'file' ? uri.toFilePath() : '所选位置';
}

/// 删除临时文件。
Future<void> deleteTemp(String path) async {
  final File file = File(path);
  if (!file.existsSync()) return;
  try {
    file.deleteSync();
  } on Object {
    // 临时目录最终会被系统回收，删除失败不阻断下载流程。
  }
}

/// 浏览器下载在 io 平台不适用。
Future<void> saveInBrowser(String name, String mime, Uint8List bytes) async {
  throw UnsupportedError('当前平台不支持浏览器下载');
}
