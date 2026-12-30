import 'package:dio/dio.dart';

import '../models/resource.dart';
import 'local_saved_io.dart' as platform;

/// 保存在应用私有目录中的本地资源元数据。
class SavedResource {
  const SavedResource({
    required this.id,
    required this.name,
    required this.kind,
    required this.size,
    required this.mime,
    required this.savedAt,
    required this.localFileName,
    this.sourcePath = '',
  });

  final String id;
  final String name;
  final String kind;
  final int size;
  final String mime;
  final DateTime savedAt;
  final String localFileName;
  final String sourcePath;

  Map<String, Object?> toJson() => <String, Object?>{
        'id': id,
        'name': name,
        'kind': kind,
        'size': size,
        'mime': mime,
        'saved_at': savedAt.toIso8601String(),
        'local_file_name': localFileName,
        'source_path': sourcePath,
      };

  factory SavedResource.fromJson(Map<String, dynamic> json) {
    return SavedResource(
      id: json['id'] as String? ?? '',
      name: json['name'] as String? ?? '',
      kind: json['kind'] as String? ?? 'other',
      size: (json['size'] as num?)?.toInt() ?? 0,
      mime: json['mime'] as String? ?? 'application/octet-stream',
      savedAt: DateTime.tryParse(json['saved_at'] as String? ?? '') ?? DateTime.now(),
      localFileName: json['local_file_name'] as String? ?? '',
      sourcePath: json['source_path'] as String? ?? '',
    );
  }
}

/// 批量导出结果汇总。
class BatchExportResult {
  const BatchExportResult({
    required this.exported,
    required this.total,
    this.destination,
    this.failed = const <String>[],
    this.canceled = false,
  });

  final int exported;
  final int total;
  final String? destination;
  final List<String> failed;
  final bool canceled;
}

/// 本地私有目录存储服务：
/// 保存与下载的资源默认落入应用私有目录（不暴露在公共下载/相册/文件 App），
/// 在主界面「本地」视图（或侧边栏「云端 / 本地」切换）中可查看、删除、单个另存为或批量导出。
class LocalSavedService {
  const LocalSavedService({this.baseDirOverride});

  /// 仅用于单元测试指定临时根目录。
  final String? baseDirOverride;

  /// 当前平台是否支持应用私有目录存储。
  bool get isSupported => platform.isSupported;

  /// 列出所有仍存在于私有目录中的已保存资源（按保存时间倒序）。
  Future<List<SavedResource>> listSaved() {
    return platform.listSaved(baseDirOverride: baseDirOverride);
  }

  /// 通过 dio 将远程资源下载到私有目录并写入清单。
  Future<SavedResource> saveFromNetwork({
    required Dio dio,
    required String url,
    required Resource resource,
    required String mime,
    ProgressCallback? onProgress,
    CancelToken? cancelToken,
  }) {
    return platform.saveFromNetwork(
      dio: dio,
      url: url,
      resource: resource,
      mime: mime,
      onProgress: onProgress,
      cancelToken: cancelToken,
      baseDirOverride: baseDirOverride,
    );
  }

  /// 解析本地私有文件的绝对路径；不存在时返回 null。
  Future<String?> resolveLocalPath(SavedResource item) {
    return platform.resolveLocalPath(item, baseDirOverride: baseDirOverride);
  }

  /// 将单个已保存资源另存为/导出到用户指定位置或公共下载目录。
  /// 用户取消时返回 null。
  Future<String?> exportOne(SavedResource item) {
    return platform.exportOne(item, baseDirOverride: baseDirOverride);
  }

  /// 批量导出选中的已保存资源到用户选择的目录（桌面）或授权目录树/下载目录（Android）。
  ///
  /// 可通过 [relativeDirs] 指定各资源 id 对应的相对子目录（以 `/` 分隔）以保留目录结构。
  Future<BatchExportResult> exportBatch(
    List<SavedResource> items, {
    Map<String, String>? relativeDirs,
  }) {
    return platform.exportBatch(
      items,
      baseDirOverride: baseDirOverride,
      relativeDirs: relativeDirs,
    );
  }

  /// 删除指定的本地已保存资源及其索引记录。
  Future<void> deleteByIds(List<String> ids) {
    return platform.deleteByIds(ids, baseDirOverride: baseDirOverride);
  }
}
