import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter/painting.dart';
import 'package:pdfx/pdfx.dart';

import '../models/resource.dart';
import 'api_service.dart';
import 'download_io.dart' show deleteTemp, downloadToTemp;
import 'playback_service.dart';

/// 预览内容读取失败（文件不存在、无权限、不支持的操作等），message 可直接展示。
class PreviewException implements Exception {
  const PreviewException(this.message);

  final String message;

  @override
  String toString() => message;
}

/// 统一错误文案：接口错误与预览错误取 message，本地文件错误转成可读描述。
String previewErrorMessage(Object error) {
  if (error is ApiException) return error.message;
  if (error is PreviewException) return error.message;
  if (error is FileSystemException) return describeLocalFileError(error);
  return '$error';
}

/// 本地文件读取失败文案：区分文件不存在与权限/IO 错误。
String describeLocalFileError(FileSystemException error) {
  if (error is PathNotFoundException) return '本地文件不存在或已被移动';
  final String detail = error.osError?.message ?? error.message;
  if (detail.isEmpty) return '无法读取本地文件';
  return '无法读取本地文件：$detail';
}

/// 流式播放所需的地址与请求头。
class StreamingEndpoint {
  const StreamingEndpoint(this.uri, {this.headers});

  final Uri uri;
  final Map<String, String>? headers;
}

/// 交给系统应用打开时落到的本地文件。
class PreparedContentFile {
  const PreparedContentFile({required this.path, required this.isTemporary, this.cleanup});

  final String path;
  final bool isTemporary;
  final Future<void> Function()? cleanup;

  Future<void> dispose() async => cleanup?.call();
}

/// 文本预览最多读取的字节数。
const int kMaxTextPreviewBytes = 2 * 1024 * 1024;

/// 预览来源：抹平云端资源与本地已保存文件在读取方式上的差异。
///
/// 预览页与各预览组件只依赖这一个接口：云端按接口地址拉取/流式播放，
/// 本地直接读本地路径，两边共用同一套预览界面与逻辑。
abstract class PreviewSource {
  const PreviewSource();

  /// 是否来自本地文件。
  bool get isLocal;

  /// 图片解码来源。
  Future<ImageProvider> imageProvider();

  /// 播放器待机时的缩略图来源；本地文件没有服务端缩略图，返回 null。
  ImageProvider? thumbnail(int width) => null;

  /// 读取文本前 [maxBytes] 字节（UTF-8，非法字节替换）。
  Future<String> readText({int maxBytes = kMaxTextPreviewBytes});

  /// 打开 PDF 文档。
  Future<PdfDocument> openPdf();

  /// 流式播放入口；本地资源无需流式，返回 null。
  StreamingEndpoint? streamingEndpoint();

  /// 流式播放：仅当 [streamingEndpoint] 非空时可用。
  PreparedPlayback prepareStreamingPlayback(PlaybackPlatform platform);

  /// 准备播放：云端下载到临时文件后播放，本地直接交给播放器读本地路径。
  Future<PreparedPlayback> preparePlayback(
    PlaybackPlatform platform, {
    ProgressCallback? onProgress,
    CancelToken? cancelToken,
  });

  /// 落成本地文件路径：本地直接返回原路径，云端下载到临时文件。
  ///
  /// 调用方负责在不再需要时调用 [PreparedContentFile.dispose]。
  Future<PreparedContentFile> materialize({
    ProgressCallback? onProgress,
    CancelToken? cancelToken,
  });
}

/// 云端资源：通过接口地址读取，鉴权头随请求下发。
class CloudPreviewSource extends PreviewSource {
  const CloudPreviewSource({required this.api, required this.resource, this.token});

  final ApiService api;
  final Resource resource;
  final String? token;

  @override
  bool get isLocal => false;

  Map<String, String> get _authHeaders {
    final String? value = token;
    if (value == null || value.isEmpty) return const <String, String>{};
    return <String, String>{'Authorization': 'Bearer $value'};
  }

  String get _filePath => '/api/resources/${resource.id}/file';

  @override
  ImageProvider? thumbnail(int width) {
    final Map<String, String> headers = _authHeaders;
    return NetworkImage(
      api.thumbnailUrl(resource.id, width: width),
      headers: headers.isEmpty ? null : headers,
    );
  }

  @override
  Future<ImageProvider> imageProvider() async {
    final Map<String, String> headers = _authHeaders;
    return NetworkImage(api.fileUrl(resource.id), headers: headers.isEmpty ? null : headers);
  }

  @override
  Future<String> readText({int maxBytes = kMaxTextPreviewBytes}) {
    return api.fetchText(resource.id, maxBytes: maxBytes);
  }

  @override
  Future<PdfDocument> openPdf() async {
    final Uint8List bytes = await api.fetchBytes(resource.id);
    return PdfDocument.openData(bytes);
  }

  @override
  StreamingEndpoint? streamingEndpoint() {
    final Map<String, String> headers = _authHeaders;
    return StreamingEndpoint(
      Uri.parse(api.fileUrl(resource.id)),
      headers: headers.isEmpty ? null : headers,
    );
  }

  @override
  PreparedPlayback prepareStreamingPlayback(PlaybackPlatform platform) {
    final StreamingEndpoint endpoint = streamingEndpoint()!;
    return platform.prepareStreaming(endpoint.uri, headers: endpoint.headers);
  }

  @override
  Future<PreparedPlayback> preparePlayback(
    PlaybackPlatform platform, {
    ProgressCallback? onProgress,
    CancelToken? cancelToken,
  }) {
    return platform.prepareDownloaded(
      api.dio,
      _filePath,
      resource.name,
      onProgress: onProgress,
      cancelToken: cancelToken,
    );
  }

  @override
  Future<PreparedContentFile> materialize({
    ProgressCallback? onProgress,
    CancelToken? cancelToken,
  }) async {
    final String tempPath = (await downloadToTemp(
      api.dio,
      _filePath,
      resource.name,
      onProgress,
      cancelToken: cancelToken,
    )).path;
    return PreparedContentFile(
      path: tempPath,
      isTemporary: true,
      cleanup: () => deleteTemp(tempPath),
    );
  }
}

/// 本地已保存文件：直接读本地路径，不经过网络。
class LocalPreviewSource extends PreviewSource {
  const LocalPreviewSource({required this.resource, required this.path});

  final Resource resource;
  final String path;

  @override
  bool get isLocal => true;

  @override
  Future<ImageProvider> imageProvider() async => FileImage(File(path));

  @override
  Future<String> readText({int maxBytes = kMaxTextPreviewBytes}) async {
    try {
      final RandomAccessFile raf = await File(path).open(mode: FileMode.read);
      try {
        final int length = await raf.length();
        final Uint8List bytes = await raf.read(length < maxBytes ? length : maxBytes);
        return utf8.decode(bytes, allowMalformed: true);
      } finally {
        await raf.close();
      }
    } on FileSystemException catch (error) {
      throw PreviewException(describeLocalFileError(error));
    }
  }

  @override
  Future<PdfDocument> openPdf() async {
    try {
      return await PdfDocument.openFile(path);
    } on FileSystemException catch (error) {
      throw PreviewException(describeLocalFileError(error));
    }
  }

  @override
  StreamingEndpoint? streamingEndpoint() => null;

  @override
  PreparedPlayback prepareStreamingPlayback(PlaybackPlatform platform) {
    throw const PreviewException('本地文件无需流式播放');
  }

  @override
  Future<PreparedPlayback> preparePlayback(
    PlaybackPlatform platform, {
    ProgressCallback? onProgress,
    CancelToken? cancelToken,
  }) async {
    await _ensureExists();
    return platform.prepareLocalFile(path);
  }

  @override
  Future<PreparedContentFile> materialize({
    ProgressCallback? onProgress,
    CancelToken? cancelToken,
  }) async {
    await _ensureExists();
    return PreparedContentFile(path: path, isTemporary: false);
  }

  Future<void> _ensureExists() async {
    try {
      if (!await File(path).exists()) {
        throw const PreviewException('本地文件不存在或已被移动');
      }
    } on FileSystemException catch (error) {
      throw PreviewException(describeLocalFileError(error));
    }
  }
}
