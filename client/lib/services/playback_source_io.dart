import 'dart:io';

import 'package:dio/dio.dart';
import 'package:video_player/video_player.dart';

import 'download_io.dart';
import 'download_service.dart';
import 'playback_service.dart';

/// io 平台的播放后端能带请求头，流式可用（决策 73）。
///
/// Android / iOS / macOS 由官方 video_player 的 `httpHeaders` 下发；
/// Windows 与 Linux 由 fvp 用 `avio.headers` 下发（决策 74）。
bool get streamingSupported => true;

PreparedPlayback prepareStreaming(Uri uri, {Map<String, String>? headers}) {
  final VideoPlayerController controller = VideoPlayerController.networkUrl(
    uri,
    httpHeaders: headers ?? const <String, String>{},
  );
  return PreparedPlayback(controller: controller, release: () => _release(controller, null));
}

Future<PreparedPlayback> prepareDownloaded(
  Dio dio,
  String path,
  String fileName, {
  ProgressCallback? onProgress,
  CancelToken? cancelToken,
}) async {
  final TempFile temp = await downloadToTemp(
    dio,
    path,
    fileName,
    onProgress,
    cancelToken: cancelToken,
  );
  final VideoPlayerController controller = VideoPlayerController.file(File(temp.path));
  return PreparedPlayback(controller: controller, release: () => _release(controller, temp.path));
}

/// 本地文件：直接交给播放后端读取本地路径。
Future<PreparedPlayback> prepareLocalFile(String path) async {
  final VideoPlayerController controller = VideoPlayerController.file(File(path));
  return PreparedPlayback(controller: controller, release: () => _release(controller, null));
}

/// 释放控制器并删除临时文件。
///
/// 临时文件在退出预览时删除，不留缓存：视频体积大，留着会白占磁盘。
Future<void> _release(VideoPlayerController controller, String? tempPath) async {
  try {
    await controller.dispose();
  } finally {
    if (tempPath != null) await deleteTemp(tempPath);
  }
}
