import 'dart:js_interop';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:web/web.dart' as web;

import 'download_service.dart';

/// Web 端由浏览器接管下载。
bool get isBrowser => true;

/// 浏览器下载不需要保存对话框。
bool get needsPicker => false;

/// Web 端不经过系统落位。
bool get usesSystemSaver => false;

/// 用 Blob 触发浏览器下载：接口需要鉴权头，无法直接交给 a 标签的 href。
Future<void> saveInBrowser(String name, String mime, Uint8List bytes) async {
  final web.Blob blob = web.Blob(
    <JSAny>[bytes.toJS].toJS,
    web.BlobPropertyBag(type: mime),
  );
  final String url = web.URL.createObjectURL(blob);

  final web.HTMLAnchorElement anchor = web.HTMLAnchorElement()
    ..href = url
    ..download = name
    ..style.display = 'none';

  web.document.body?.append(anchor);
  anchor.click();
  anchor.remove();
  web.URL.revokeObjectURL(url);
}

/// Web 端没有本地路径，不应被调用。
Future<String?> pickSavePath(String suggestedName) async {
  throw UnsupportedError('浏览器由下载行为接管，无需选择路径');
}

/// Web 端没有本地路径，不应被调用。
Future<String> defaultSavePath(String name) async {
  throw UnsupportedError('浏览器由下载行为接管，无需选择路径');
}

/// Web 端不落盘，不应被调用。
Future<int> fetchToFile(
  Dio dio,
  String url,
  String targetPath,
  ProgressCallback? onProgress,
) async {
  throw UnsupportedError('浏览器由下载行为接管，不写入本地文件');
}

/// Web 端不落盘，不应被调用。
Future<TempFile> downloadToTemp(
  Dio dio,
  String url,
  String fileName,
  ProgressCallback? onProgress, {
  CancelToken? cancelToken,
}) async {
  throw UnsupportedError('浏览器由下载行为接管，不写入临时文件');
}

/// Web 端不落盘，不应被调用。
Future<String?> saveTempFile(
  TempFile temp, {
  required String fileName,
  required String mime,
  required bool chooseLocation,
}) async {
  throw UnsupportedError('浏览器由下载行为接管，不需要系统落位');
}

/// Web 端没有临时文件。
Future<void> deleteTemp(String path) async {}
