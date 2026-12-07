import 'dart:typed_data';

import 'package:dio/dio.dart';

/// 未识别平台：下载不可用，调用即报错。
bool get isBrowser => false;

/// 未知平台按需要对话框处理。
bool get needsPicker => true;

Future<String?> pickSavePath(String suggestedName) async {
  throw UnsupportedError('当前平台不支持保存文件');
}

Future<String> defaultSavePath(String name) async {
  throw UnsupportedError('当前平台不支持保存文件');
}

Future<int> fetchToFile(
  Dio dio,
  String url,
  String targetPath,
  ProgressCallback? onProgress,
) async {
  throw UnsupportedError('当前平台不支持保存文件');
}

Future<void> saveInBrowser(String name, String mime, Uint8List bytes) async {
  throw UnsupportedError('当前平台不支持浏览器下载');
}
