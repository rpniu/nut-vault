import 'package:dio/dio.dart';

import 'playback_service.dart';

/// 非 IO 平台（如 Web）的播放源占位实现，避免静态引入 dart:io。
bool get streamingSupported => false;

PreparedPlayback prepareStreaming(Uri uri, {Map<String, String>? headers}) {
  throw UnsupportedError('当前平台不支持流式播放');
}

Future<PreparedPlayback> prepareDownloaded(
  Dio dio,
  String path,
  String fileName, {
  ProgressCallback? onProgress,
  CancelToken? cancelToken,
}) async {
  throw UnsupportedError('当前平台不支持下载后播放');
}

Future<PreparedPlayback> prepareLocalFile(String path) async {
  throw UnsupportedError('当前平台不支持本地文件播放');
}
