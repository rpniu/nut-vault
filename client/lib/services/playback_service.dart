import 'package:dio/dio.dart';
import 'package:video_player/video_player.dart';

import 'playback_source_stub.dart'
    if (dart.library.io) 'playback_source_io.dart' as platform;

/// 已准备好的播放源：控制器与它占用的本地资源。
class PreparedPlayback {
  const PreparedPlayback({required this.controller, required this.release});

  final VideoPlayerController controller;

  /// 释放控制器与本地资源（临时文件或 Blob URL）。
  ///
  /// 清理失败不应盖住播放错误，因此实现里不再向外抛。
  final Future<void> Function() release;
}

/// 各平台的播放源准备方式，抽出来便于替换与测试。
abstract class PlaybackPlatform {
  /// 流式播放是否可用。
  bool get streamingSupported;

  /// 流式播放：把网络地址交给播放后端，鉴权头由平台实现下发。
  PreparedPlayback prepareStreaming(Uri uri, {Map<String, String>? headers});

  /// 下载后播放：带鉴权头把文件取到本地，再交给播放后端本地播放。
  ///
  /// 取消时抛出 DioException（`CancelToken.isCancel` 为真），由调用方决定提示。
  Future<PreparedPlayback> prepareDownloaded(
    Dio dio,
    String path,
    String fileName, {
    ProgressCallback? onProgress,
    CancelToken? cancelToken,
  });

  /// 本地文件播放：直接把本地路径交给播放后端，无需网络。
  Future<PreparedPlayback> prepareLocalFile(String path);
}

/// 使用条件导入的系统实现。
class SystemPlaybackPlatform implements PlaybackPlatform {
  const SystemPlaybackPlatform();

  @override
  bool get streamingSupported => platform.streamingSupported;

  @override
  PreparedPlayback prepareStreaming(Uri uri, {Map<String, String>? headers}) {
    return platform.prepareStreaming(uri, headers: headers);
  }

  @override
  Future<PreparedPlayback> prepareDownloaded(
    Dio dio,
    String path,
    String fileName, {
    ProgressCallback? onProgress,
    CancelToken? cancelToken,
  }) {
    return platform.prepareDownloaded(
      dio,
      path,
      fileName,
      onProgress: onProgress,
      cancelToken: cancelToken,
    );
  }

  @override
  Future<PreparedPlayback> prepareLocalFile(String path) {
    return platform.prepareLocalFile(path);
  }
}
