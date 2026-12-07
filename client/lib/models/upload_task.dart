import '../services/upload_source.dart';

/// 上传任务的阶段。
enum UploadState {
  /// 排队等待。
  queued,

  /// 正在计算内容哈希。
  hashing,

  /// 正在上传分片。
  uploading,

  /// 分片已传完，正在请求合并。
  completing,

  /// 已完成。
  done,

  /// 失败且重试次数已用尽。
  failed,

  /// 已取消。
  canceled,
}

extension UploadStateText on UploadState {
  /// 界面上展示的中文状态。
  String get label => switch (this) {
        UploadState.queued => '排队中',
        UploadState.hashing => '校验中',
        UploadState.uploading => '上传中',
        UploadState.completing => '整理中',
        UploadState.done => '已完成',
        UploadState.failed => '失败',
        UploadState.canceled => '已取消',
      };

  /// 是否还在进行中（进行中的任务不允许重复取消）。
  bool get isRunning =>
      this == UploadState.hashing ||
      this == UploadState.uploading ||
      this == UploadState.completing;

  /// 是否已经结束（完成、失败或取消）。
  bool get isTerminal =>
      this == UploadState.done || this == UploadState.failed || this == UploadState.canceled;
}

/// 上传完成后的去向，与服务端 complete 响应的 status 对应。
class UploadResultStatus {
  /// 管理员上传，直接入库。
  static const String active = 'active';

  /// 普通用户上传，进入待审核。
  static const String pending = 'pending';
}

/// 单个上传任务。
class UploadTask {
  const UploadTask({
    required this.id,
    required this.name,
    required this.size,
    required this.targetPath,
    required this.source,
    this.state = UploadState.queued,
    this.uploadedBytes = 0,
    this.doneChunks = 0,
    this.totalChunks = 1,
    this.chunkSize = 5 * 1024 * 1024,
    this.uploadId,
    this.contentHash,
    this.error,
    this.resultPath,
    this.resultStatus,
    this.retries = 0,
    this.duplicate = false,
  });

  /// 本地任务标识，与上传会话 ID 无关。
  final String id;

  /// 文件名。
  final String name;

  /// 文件字节数。
  final int size;

  /// 目标目录。
  final String targetPath;

  /// 数据源。
  final UploadSource source;

  /// 当前阶段。
  final UploadState state;

  /// 已上传字节数，用于进度条。
  final int uploadedBytes;

  /// 已成功上传的分片数。
  final int doneChunks;

  /// 分片总数。
  final int totalChunks;

  /// 分片大小，以服务端创建会话时返回的为准。
  final int chunkSize;

  /// 服务端的上传会话 ID。
  final String? uploadId;

  /// 内容哈希，格式 `sha256:<64 位十六进制>`。
  final String? contentHash;

  /// 失败原因。
  final String? error;

  /// 完成后资源的路径。
  final String? resultPath;

  /// 完成后的状态，取值见 [UploadResultStatus]。
  final String? resultStatus;

  /// 已重试次数。
  final int retries;

  /// 是否因内容重复而未上传。
  final bool duplicate;

  /// 进度，0 到 1。
  double get progress {
    if (size <= 0) return 0;
    return (uploadedBytes / size).clamp(0.0, 1.0);
  }

  /// 完成提示：入库还是等待审核，由上传者的角色决定（决策 56）。
  String get doneHint {
    if (duplicate) return '内容已存在，未重复上传';
    if (resultStatus == UploadResultStatus.pending) return '已提交，等待管理员审核';
    if (resultStatus == UploadResultStatus.active) return '已入库';
    return '已完成';
  }

  UploadTask copyWith({
    String? name,
    UploadState? state,
    int? uploadedBytes,
    int? doneChunks,
    int? totalChunks,
    int? chunkSize,
    Object? uploadId = _keep,
    Object? contentHash = _keep,
    Object? error = _keep,
    Object? resultPath = _keep,
    Object? resultStatus = _keep,
    int? retries,
    bool? duplicate,
  }) {
    return UploadTask(
      id: id,
      name: name ?? this.name,
      size: size,
      targetPath: targetPath,
      source: source,
      state: state ?? this.state,
      uploadedBytes: uploadedBytes ?? this.uploadedBytes,
      doneChunks: doneChunks ?? this.doneChunks,
      totalChunks: totalChunks ?? this.totalChunks,
      chunkSize: chunkSize ?? this.chunkSize,
      uploadId: identical(uploadId, _keep) ? this.uploadId : uploadId as String?,
      contentHash: identical(contentHash, _keep) ? this.contentHash : contentHash as String?,
      error: identical(error, _keep) ? this.error : error as String?,
      resultPath: identical(resultPath, _keep) ? this.resultPath : resultPath as String?,
      resultStatus: identical(resultStatus, _keep) ? this.resultStatus : resultStatus as String?,
      retries: retries ?? this.retries,
      duplicate: duplicate ?? this.duplicate,
    );
  }
}

/// copyWith 中用于区分「未传参」与「显式传 null」。
const Object _keep = Object();
