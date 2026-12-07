import 'dart:io';

import 'package:dio/dio.dart';
import 'package:file_selector/file_selector.dart';
import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';

/// 是否由浏览器接管下载。io 平台恒为 false。
bool get isBrowser => false;

/// 桌面端需要弹保存对话框，移动端直接落到下载目录（决策 59）。
bool get needsPicker {
  return switch (defaultTargetPlatform) {
    TargetPlatform.windows || TargetPlatform.macOS || TargetPlatform.linux => true,
    _ => false,
  };
}

/// 弹出保存对话框，用户取消时返回 null。
///
/// 只用它取目标路径，文件内容由 dio 流式写入，避免把大文件读进内存。
Future<String?> pickSavePath(String suggestedName) async {
  if (!needsPicker) return null;
  final FileSaveLocation? location = await getSaveLocation(suggestedName: suggestedName);
  return location?.path;
}

/// 移动端的默认落位：系统下载目录，取不到时退回应用目录。
Future<String> defaultSavePath(String name) async {
  Directory? dir;
  try {
    dir = await getDownloadsDirectory();
  } on Object {
    dir = null;
  }
  dir ??= await _fallbackDir();
  return _uniquePath(dir, name);
}

Future<Directory> _fallbackDir() async {
  if (defaultTargetPlatform == TargetPlatform.android) {
    final Directory? external = await getExternalStorageDirectory();
    if (external != null) return external;
  }
  return getApplicationDocumentsDirectory();
}

/// 同名文件已存在时追加序号，避免覆盖。
String _uniquePath(Directory dir, String name) {
  String candidate = '${dir.path}${Platform.pathSeparator}$name';
  if (!File(candidate).existsSync()) return candidate;

  final int dot = name.lastIndexOf('.');
  final String base = dot > 0 ? name.substring(0, dot) : name;
  final String ext = dot > 0 ? name.substring(dot) : '';

  for (int i = 1; i < 1000; i++) {
    candidate = '${dir.path}${Platform.pathSeparator}$base($i)$ext';
    if (!File(candidate).existsSync()) return candidate;
  }
  return '${dir.path}${Platform.pathSeparator}$base${DateTime.now().millisecondsSinceEpoch}$ext';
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

/// 浏览器下载在 io 平台不适用。
Future<void> saveInBrowser(String name, String mime, Uint8List bytes) async {
  throw UnsupportedError('当前平台不支持浏览器下载');
}
