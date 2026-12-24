import 'package:dio/dio.dart';

import '../models/resource.dart';
import 'local_saved_service.dart';

bool get isSupported => false;

Future<List<SavedResource>> listSaved({String? baseDirOverride}) async => const <SavedResource>[];

Future<SavedResource> saveFromNetwork({
  required Dio dio,
  required String url,
  required Resource resource,
  required String mime,
  ProgressCallback? onProgress,
  CancelToken? cancelToken,
  String? baseDirOverride,
}) async {
  throw UnsupportedError('当前平台不支持应用私有目录保存');
}

Future<String?> resolveLocalPath(SavedResource item, {String? baseDirOverride}) async => null;

Future<String?> exportOne(SavedResource item, {String? baseDirOverride}) async {
  throw UnsupportedError('当前平台不支持导出');
}

Future<BatchExportResult> exportBatch(
  List<SavedResource> items, {
  String? baseDirOverride,
}) async {
  throw UnsupportedError('当前平台不支持批量导出');
}

Future<void> deleteByIds(List<String> ids, {String? baseDirOverride}) async {}
