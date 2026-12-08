import 'package:dio/dio.dart';

import 'playback_service.dart';

/// 未识别平台：播放不可用，调用即报错。
bool get streamingSupported => false;

PreparedPlayback prepareStreaming(Uri uri, {Map<String, String>? headers}) {
  throw UnsupportedError('当前平台不支持播放');
}

Future<PreparedPlayback> prepareDownloaded(
  Dio dio,
  String path,
  String fileName, {
  ProgressCallback? onProgress,
  CancelToken? cancelToken,
}) async {
  throw UnsupportedError('当前平台不支持播放');
}
