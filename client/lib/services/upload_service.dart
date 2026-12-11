import 'dart:async';
import 'dart:collection';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core/constants.dart';
import '../models/upload_task.dart';
import 'api_service.dart';
import 'providers.dart';
import 'upload_source.dart';

/// 同时上传的文件数。分片在文件内串行，避免多个大文件互相抢占带宽。
const int kMaxConcurrentUploads = 3;

/// 单个请求失败后的重试次数（不含首次），与决策 69 一致。
const int kMaxUploadRetries = 3;

/// 进度上报的最小间隔字节数，避免每一小块都刷新界面。
const int _progressStep = 256 * 1024;

/// 上传队列：加入文件后自动排队、分片上传、失败重试、可取消。
///
/// 分片大小以服务端创建会话时返回的为准，客户端不自行假设；
/// 重试时先查会话的已传分片，跳过已完成部分，实现断点续传（决策 44）。
class UploadQueue extends Notifier<List<UploadTask>> {
  final Map<String, CancelToken> _tokens = <String, CancelToken>{};
  // 取消时发起的服务端会话清理，重试前必须等它完成。
  final Map<String, Future<void>> _discards = <String, Future<void>>{};
  final _Semaphore _gate = _Semaphore(kMaxConcurrentUploads);
  int _sequence = 0;
  bool _disposed = false;

  @override
  List<UploadTask> build() {
    ref.onDispose(() {
      _disposed = true;
      for (final CancelToken token in _tokens.values) {
        token.cancel('界面已关闭');
      }
      _tokens.clear();
    });
    return const <UploadTask>[];
  }

  /// 是否有尚未结束的任务。
  bool get hasRunning => state.any((UploadTask task) => !task.state.isTerminal);

  /// 加入一批文件，返回本地任务 ID。
  ///
  /// [targetPath] 是默认目标目录；文件自带 [UploadFile.targetPath] 时以文件为准。
  List<String> enqueue(List<UploadFile> files, {required String targetPath}) {
    final List<UploadTask> added = <UploadTask>[];
    for (final UploadFile file in files) {
      final String id = 'task-${_sequence++}';
      added.add(
        UploadTask(
          id: id,
          name: file.name,
          size: file.size,
          targetPath: file.targetPath ?? targetPath,
          source: file.toSource(),
          totalChunks: _chunkCount(file.size, kChunkSize),
        ),
      );
    }
    if (added.isEmpty) return const <String>[];

    state = <UploadTask>[...state, ...added];
    for (final UploadTask task in added) {
      unawaited(_run(task.id));
    }
    return added.map((UploadTask task) => task.id).toList();
  }

  /// 取消任务：中断进行中的请求，并尽力删除服务端会话。
  void cancel(String id) {
    final UploadTask? task = _find(id);
    if (task == null || task.state.isTerminal) return;

    _tokens[id]?.cancel('用户取消');
    _update(id, (UploadTask t) => t.copyWith(state: UploadState.canceled));
    final String? uploadId = task.uploadId;
    if (uploadId != null) {
      // 记下清理任务：重试要等它完成，否则查询会话状态可能早于删除，
      // 拿到已传分片后继续上传，随后 404 让任务直接失败。
      _discards[id] = _discardSession(uploadId);
    }
  }

  /// 重试已失败或已取消的任务。会话仍有效时从断点续传。
  Future<void> retry(String id) async {
    final UploadTask? task = _find(id);
    if (task == null || !task.state.isTerminal || task.state == UploadState.done) return;

    final bool wasCanceled = task.state == UploadState.canceled;
    final Future<void>? discarding = _discards.remove(id);
    if (discarding != null) await discarding;

    _update(
      id,
      (UploadTask t) => t.copyWith(
        state: UploadState.queued,
        error: null,
        uploadedBytes: 0,
        retries: 0,
        duplicate: false,
        // 取消时服务端会话已被删除，重试必须新建；失败重试保留会话以便断点续传。
        uploadId: wasCanceled ? null : t.uploadId,
      ),
    );
    unawaited(_run(id));
  }

  /// 移除单个已结束的任务。
  void remove(String id) {
    _discards.remove(id);
    state = state.where((UploadTask task) => task.id != id).toList();
  }

  /// 清空所有已结束的任务。
  void clearFinished() {
    for (final UploadTask task in state.where((UploadTask t) => t.state.isTerminal)) {
      _discards.remove(task.id);
    }
    state = state.where((UploadTask task) => !task.state.isTerminal).toList();
  }

  // ---------------------------------------------------------------- 内部

  Future<void> _run(String id) async {
    final UploadTask? pending = _find(id);
    if (pending == null) return;

    final CancelToken token = CancelToken();
    _tokens[id] = token;

    await _gate.acquire();
    try {
      if (_find(id)?.state == UploadState.canceled) return;
      await _upload(id, token);
    } on _DuplicateException catch (err) {
      // 内容已在库中：不算失败，直接给出已有位置。
      _update(
        id,
        (UploadTask t) => t.copyWith(
          state: UploadState.done,
          duplicate: true,
          uploadedBytes: t.size,
          resultPath: err.existingPath.isEmpty ? null : err.existingPath,
        ),
      );
    } on ApiException catch (err) {
      _fail(id, err.message);
    } on DioException catch (err) {
      if (CancelToken.isCancel(err)) return;
      _fail(id, ApiService.toApiException(err).message);
    } on _CanceledException {
      return;
    } catch (err) {
      _fail(id, err.toString());
    } finally {
      _gate.release();
      _tokens.remove(id);
    }
  }

  Future<void> _upload(String id, CancelToken token) async {
    final UploadTask task = _find(id)!;
    final ApiService api = ref.read(apiServiceProvider);

    // 已经计算过哈希的重试不必再算一遍。
    String? hash = task.contentHash;
    if (hash == null) {
      _update(id, (UploadTask t) => t.copyWith(state: UploadState.hashing));
      try {
        hash = await task.source.hash();
        _update(id, (UploadTask t) => t.copyWith(contentHash: hash));
      } catch (_) {
        // 读不了内容就不带哈希，服务端仍能接收，只是少了提前判重。
        hash = null;
      }
    }
    _throwIfCanceled(token);

    // 有会话则先查已传分片，实现断点续传。
    String? uploadId = task.uploadId;
    int chunkSize = task.chunkSize;
    int totalChunks = task.totalChunks;
    Set<int> done = <int>{};

    if (uploadId != null) {
      try {
        final dynamic data = await api.get('/api/uploads/$uploadId');
        final Map<String, dynamic> status = data as Map<String, dynamic>;
        done = ((status['uploaded_chunks'] as List<dynamic>?) ?? const <dynamic>[])
            .map((dynamic e) => e as int)
            .toSet();
        totalChunks = (status['total_chunks'] as num?)?.toInt() ?? totalChunks;
      } on ApiException catch (err) {
        // 会话已过期或被清理，重新创建；其余错误继续抛出。
        if (err.statusCode == 404) {
          uploadId = null;
          done = <int>{};
        } else {
          rethrow;
        }
      }
    }

    if (uploadId == null) {
      final _CreatedUpload created = await _withRetry(
        id,
        token,
        () => _createUpload(api, task, hash, token),
      );
      uploadId = created.uploadId;
      chunkSize = created.chunkSize;
      totalChunks = created.totalChunks;
      _update(
        id,
        (UploadTask t) => t.copyWith(
          uploadId: uploadId,
          chunkSize: chunkSize,
          totalChunks: totalChunks,
        ),
      );

      // 建会话期间被取消：cancel() 当时还拿不到 uploadId，这里补一次清理，
      // 否则会话留在服务端直到过期。
      if (token.isCancelled) {
        await _discardSession(uploadId);
        throw const _CanceledException();
      }
    }

    // 断点续传时把已传分片的字节数计入进度。
    int uploadedBytes = 0;
    for (final int index in done) {
      uploadedBytes += _chunkLength(index, task.size, chunkSize);
    }
    _update(
      id,
      (UploadTask t) => t.copyWith(
        state: UploadState.uploading,
        uploadedBytes: uploadedBytes,
        doneChunks: done.length,
      ),
    );

    for (int index = 0; index < totalChunks; index++) {
      if (done.contains(index)) continue;
      _throwIfCanceled(token);

      final int start = index * chunkSize;
      final int end = start + chunkSize > task.size ? task.size : start + chunkSize;
      final Uint8List bytes = await _readChunk(task.source, start, end);
      _throwIfCanceled(token);

      final int base = uploadedBytes;
      await _withRetry(
        id,
        token,
        () => _putChunk(
          api: api,
          uploadId: uploadId!,
          index: index,
          bytes: bytes,
          base: base,
          taskId: id,
          token: token,
        ),
      );

      uploadedBytes = base + bytes.length;
      _update(
        id,
        (UploadTask t) => t.copyWith(
          uploadedBytes: uploadedBytes,
          doneChunks: index + 1,
        ),
      );
    }

    _update(id, (UploadTask t) => t.copyWith(state: UploadState.completing));
    final _CompletedUpload completed = await _withRetry(
      id,
      token,
      () => _completeUpload(api, uploadId!, token),
    );

    _update(
      id,
      (UploadTask t) => t.copyWith(
        state: UploadState.done,
        uploadedBytes: task.size,
        resultPath: completed.path,
        resultStatus: completed.status,
      ),
    );
  }

  Future<_CreatedUpload> _createUpload(
    ApiService api,
    UploadTask task,
    String? hash,
    CancelToken token,
  ) async {
    try {
      final Response<dynamic> response = await api.dio.post<dynamic>(
        '/api/uploads',
        data: <String, dynamic>{
          'filename': task.name,
          'size': task.size,
          'path': task.targetPath,
          'on_conflict': 'rename',
          'hash': ?hash,
        },
        cancelToken: token,
      );
      final Map<String, dynamic> data = response.data as Map<String, dynamic>;
      return _CreatedUpload(
        uploadId: data['upload_id'] as String,
        chunkSize: (data['chunk_size'] as num).toInt(),
        totalChunks: (data['total_chunks'] as num).toInt(),
      );
    } on DioException catch (err) {
      // 内容重复：服务端返回 409 与已有资源，直接按完成处理。
      if (err.response?.statusCode == 409) {
        throw _DuplicateException(_existingPathOf(err.response?.data));
      }
      rethrow;
    }
  }

  Future<void> _putChunk({
    required ApiService api,
    required String uploadId,
    required int index,
    required Uint8List bytes,
    required int base,
    required String taskId,
    required CancelToken token,
  }) async {
    int reported = 0;
    await api.dio.put<void>(
      '/api/uploads/$uploadId/chunks/$index',
      data: bytes,
      options: Options(
        contentType: 'application/octet-stream',
        headers: <String, dynamic>{
          Headers.contentLengthHeader: bytes.length,
        },
      ),
      cancelToken: token,
      onSendProgress: (int sent, int total) {
        // 节流：变化超过阈值或到齐才刷新界面。
        if (sent - reported < _progressStep && sent != total) return;
        reported = sent;
        _update(taskId, (UploadTask t) => t.copyWith(uploadedBytes: base + sent));
      },
    );
  }

  Future<_CompletedUpload> _completeUpload(ApiService api, String uploadId, CancelToken token) async {
    final Response<dynamic> response = await api.dio.post<dynamic>(
      '/api/uploads/$uploadId/complete',
      cancelToken: token,
    );
    final Map<String, dynamic> data = response.data as Map<String, dynamic>;
    final Map<String, dynamic> resource = data['resource'] as Map<String, dynamic>? ?? const <String, dynamic>{};
    return _CompletedUpload(
      path: resource['path'] as String?,
      status: data['status'] as String?,
    );
  }

  /// 失败后按指数退避重试，最多 [kMaxUploadRetries] 次。
  Future<T> _withRetry<T>(String taskId, CancelToken token, Future<T> Function() action) async {
    int attempt = 0;
    while (true) {
      try {
        return await action();
      } on _DuplicateException {
        rethrow;
      } catch (err) {
        if (_isCancel(err) || err is _CanceledException || !_retryable(err)) {
          rethrow;
        }
        if (attempt >= kMaxUploadRetries) rethrow;

        attempt++;
        _update(taskId, (UploadTask t) => t.copyWith(retries: t.retries + 1));
        await Future<void>.delayed(Duration(milliseconds: 400 * (1 << (attempt - 1))));
        _throwIfCanceled(token);
      }
    }
  }

  void _throwIfCanceled(CancelToken token) {
    if (token.isCancelled) throw const _CanceledException();
  }

  Future<Uint8List> _readChunk(UploadSource source, int start, int end) async {
    final BytesBuilder builder = BytesBuilder(copy: false);
    await for (final List<int> chunk in source.openRange(start, end)) {
      builder.add(chunk);
    }
    final Uint8List bytes = builder.takeBytes();
    if (bytes.length != end - start) {
      throw ApiException('读取文件失败：分片长度不符');
    }
    return bytes;
  }

  Future<void> _discardSession(String uploadId) async {
    try {
      await ref.read(apiServiceProvider).dio.delete<void>('/api/uploads/$uploadId');
    } catch (_) {
      // 会话过期后由服务端清理，这里忽略失败。
    }
  }

  void _fail(String id, String message) {
    if (_disposed) return;
    _update(id, (UploadTask t) => t.copyWith(state: UploadState.failed, error: message));
  }

  UploadTask? _find(String id) {
    for (final UploadTask task in state) {
      if (task.id == id) return task;
    }
    return null;
  }

  void _update(String id, UploadTask Function(UploadTask task) transform) {
    if (_disposed) return;
    bool changed = false;
    final List<UploadTask> next = <UploadTask>[];
    for (final UploadTask task in state) {
      if (task.id == id) {
        changed = true;
        next.add(transform(task));
      } else {
        next.add(task);
      }
    }
    if (changed) state = next;
  }
}

/// 上传队列。
final NotifierProvider<UploadQueue, List<UploadTask>> uploadQueueProvider =
    NotifierProvider<UploadQueue, List<UploadTask>>(UploadQueue.new);

/// 是否正在上传，供界面显示进度入口。
final Provider<bool> uploadingProvider = Provider<bool>((Ref ref) {
  return ref.watch(uploadQueueProvider).any((UploadTask task) => !task.state.isTerminal);
});

/// 待上传的文件，由界面从文件选择器转换而来。
class UploadFile {
  const UploadFile({
    required this.name,
    required this.size,
    this.path,
    this.bytes,
    this.targetPath,
  });

  final String name;
  final int size;
  final String? path;
  final Uint8List? bytes;

  /// 上传目标目录；为空时用 [UploadQueue.enqueue] 传入的目录。
  ///
  /// 文件夹上传按相对结构给每个文件单独的目标目录。
  final String? targetPath;

  UploadSource toSource() => UploadSource.create(path: path, bytes: bytes, size: size);
}

/// 判断错误是否值得重试：网络错误、超时、5xx 与 429 可重试，其余客户端错误不重试。
bool _retryable(Object err) {
  final int? code;
  if (err is ApiException) {
    code = err.statusCode;
  } else if (err is DioException) {
    code = err.response?.statusCode;
  } else {
    return false;
  }
  return code == null || code == 429 || code >= 500;
}

/// 是否为用户主动取消。
bool _isCancel(Object err) => err is DioException && CancelToken.isCancel(err);

/// 从 409 响应体中取出已有资源的路径。
String _existingPathOf(Object? payload) {
  if (payload is! Map<String, dynamic>) return '';
  final Object? existing = payload['existing'];
  if (existing is! Map<String, dynamic>) return '';
  final Object? path = existing['path'];
  return path is String ? path : '';
}

/// 分片数。
int _chunkCount(int size, int chunkSize) {
  if (size <= 0) return 0;
  return (size + chunkSize - 1) ~/ chunkSize;
}

/// 第 index 片的字节数，最后一片可能短于分片大小。
int _chunkLength(int index, int size, int chunkSize) {
  final int start = index * chunkSize;
  if (start >= size) return 0;
  final int end = start + chunkSize > size ? size : start + chunkSize;
  return end - start;
}

/// 创建会话的结果。
class _CreatedUpload {
  const _CreatedUpload({
    required this.uploadId,
    required this.chunkSize,
    required this.totalChunks,
  });

  final String uploadId;
  final int chunkSize;
  final int totalChunks;
}

/// 合并完成的结果。
class _CompletedUpload {
  const _CompletedUpload({this.path, this.status});

  final String? path;
  final String? status;
}

/// 内容重复：服务端已有相同内容。
class _DuplicateException implements Exception {
  const _DuplicateException(this.existingPath);

  final String existingPath;
}

/// 任务被取消。
class _CanceledException implements Exception {
  const _CanceledException();
}

/// 限制并发数的信号量。
class _Semaphore {
  _Semaphore(this.limit);

  final int limit;
  int _active = 0;
  final Queue<Completer<void>> _waiters = Queue<Completer<void>>();

  Future<void> acquire() {
    if (_active < limit) {
      _active++;
      return Future<void>.value();
    }
    final Completer<void> waiter = Completer<void>();
    _waiters.add(waiter);
    return waiter.future;
  }

  void release() {
    if (_waiters.isNotEmpty) {
      // 名额直接移交，_active 保持不变。
      _waiters.removeFirst().complete();
      return;
    }
    if (_active > 0) _active--;
  }
}
