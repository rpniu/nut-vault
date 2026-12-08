import 'dart:js_interop';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:video_player/video_player.dart';
import 'package:web/web.dart' as web;

import 'download_service.dart';
import 'playback_service.dart';

/// Web 端不提供流式（决策 73）。
///
/// `<video>` 无法携带 `Authorization` 头，而服务端只接受 Bearer 头，
/// 因此流式请求必然 401；只能先带鉴权头取到字节再播。
bool get streamingSupported => false;

PreparedPlayback prepareStreaming(Uri uri, {Map<String, String>? headers}) {
  throw UnsupportedError('Web 端不支持流式播放');
}

Future<PreparedPlayback> prepareDownloaded(
  Dio dio,
  String path,
  String fileName, {
  ProgressCallback? onProgress,
  CancelToken? cancelToken,
}) async {
  final Response<List<int>> response = await dio.get<List<int>>(
    path,
    options: Options(responseType: ResponseType.bytes),
    onReceiveProgress: onProgress,
    cancelToken: cancelToken,
  );
  final Uint8List bytes = Uint8List.fromList(response.data ?? const <int>[]);

  // 整份读进内存换取可播放：Web 端没有本地文件可落盘，这是下载后播放的固有代价。
  final web.Blob blob = web.Blob(
    <JSAny>[bytes.toJS].toJS,
    web.BlobPropertyBag(type: mimeOf(fileName)),
  );
  final String url = web.URL.createObjectURL(blob);
  final VideoPlayerController controller = VideoPlayerController.networkUrl(Uri.parse(url));

  return PreparedPlayback(
    controller: controller,
    release: () async {
      await controller.dispose();
      web.URL.revokeObjectURL(url);
    },
  );
}
