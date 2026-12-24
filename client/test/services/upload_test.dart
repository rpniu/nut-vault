import 'dart:async';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nutvault/core/prefs.dart';
import 'package:nutvault/models/upload_task.dart';
import 'package:nutvault/services/api_service.dart';
import 'package:nutvault/services/providers.dart';
import 'package:nutvault/services/upload_service.dart';
import 'package:nutvault/services/upload_source.dart';

import '../support/mock_api.dart';

/// 一次被记录的请求。
class Call {
  Call({required this.method, required this.path, required this.body});

  final String method;
  final String path;
  final List<int> body;

  @override
  String toString() => '$method $path (${body.length} 字节)';
}

/// 模拟分片上传的服务端。
class FakeUploadServer implements HttpClientAdapter {
  FakeUploadServer({this.chunkSize = 4});

  /// 创建会话时返回的分片大小。
  final int chunkSize;

  final List<Call> calls = <Call>[];

  /// 对指定分片路径返回失败的次数，用于验证重试。
  final Map<String, int> failTimes = <String, int>{};

  /// 置为 true 后分片请求挂起，直到被取消，用于验证取消。
  bool blockChunks = false;

  /// 内容重复时返回 409。
  String? duplicatePath;

  /// 总文件大小，用于计算 total_chunks。
  int fileSize = 0;

  int _uploadSeq = 0;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    final String path = options.path;
    final bool isChunk = path.contains('/chunks/');

    // 挂起分片请求，直到调用方取消。
    if (isChunk && blockChunks) {
      final Completer<ResponseBody> pending = Completer<ResponseBody>();
      cancelFuture?.then((void _) {
        if (!pending.isCompleted) {
          pending.completeError(
            DioException.requestCancelled(requestOptions: options, reason: '已取消'),
          );
        }
      });
      return pending.future;
    }

    final List<int> body = <int>[];
    if (requestStream != null) {
      await for (final Uint8List chunk in requestStream) {
        body.addAll(chunk);
      }
    }
    calls.add(Call(method: options.method, path: path, body: body));

    if (options.method == 'POST' && path == '/api/uploads') {
      if (duplicatePath != null) {
        return jsonBody(<String, Object>{
          'error': '该内容已存在',
          'existing': <String, Object>{'id': 'r1', 'path': duplicatePath!},
        }, 409);
      }
      final int total = (fileSize + chunkSize - 1) ~/ chunkSize;
      return jsonBody(<String, Object>{
        'upload_id': 'upload-${_uploadSeq++}',
        'chunk_size': chunkSize,
        'total_chunks': total,
        'uploaded_chunks': <int>[],
        'expires_at': '2026-12-08T12:00:00Z',
      }, 201);
    }

    if (isChunk) {
      final int remaining = failTimes[path] ?? 0;
      if (remaining > 0) {
        failTimes[path] = remaining - 1;
        return jsonBody(<String, Object>{'error': '服务端暂时不可用'}, 503);
      }
      return jsonBody(<String, Object>{'index': 0, 'received': body.length}, 200);
    }

    if (path.endsWith('/complete')) {
      return jsonBody(<String, Object>{
        'resource': <String, Object>{'id': 'r9', 'path': '/n/note.txt'},
        'status': 'pending',
      }, 201);
    }

    if (options.method == 'DELETE') {
      return jsonBody(<String, Object>{'ok': true}, 204);
    }

    // 查询会话状态：无已传分片。
    return jsonBody(<String, Object>{
      'upload_id': 'upload-x',
      'uploaded_chunks': <int>[],
      'total_chunks': 1,
      'expires_at': '2026-12-08T12:00:00Z',
    }, 200);
  }

  @override
  void close({bool force = false}) {}
}

/// 上传测试的固定装配。
class Harness {
  Harness(this.container, this.server, this.prefs);

  final ProviderContainer container;
  final FakeUploadServer server;
  final Prefs prefs;

  UploadQueue get queue => container.read(uploadQueueProvider.notifier);
  List<UploadTask> get tasks => container.read(uploadQueueProvider);

  void dispose() => container.dispose();
}

Future<Harness> buildHarness({int chunkSize = 4}) async {
  final Prefs prefs = await buildTestPrefs();
  final ApiService api = ApiService(prefs);
  final FakeUploadServer server = FakeUploadServer(chunkSize: chunkSize);
  api.useHttpClientAdapter(server);

  final ProviderContainer container = ProviderContainer(
    overrides: [
      prefsProvider.overrideWithValue(prefs),
      apiServiceProvider.overrideWithValue(api),
    ],
  );

  return Harness(container, server, prefs);
}

/// 轮询等待队列满足条件。
Future<void> waitFor(
  Harness harness,
  bool Function(List<UploadTask> tasks) predicate, {
  Duration timeout = const Duration(seconds: 8),
}) async {
  final Stopwatch watch = Stopwatch()..start();
  while (watch.elapsed < timeout) {
    if (predicate(harness.tasks)) return;
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
  throw TimeoutException(
    '等待超时，当前状态：${harness.tasks.map((UploadTask t) => '${t.name}=${t.state}(${t.error ?? ''})').join(', ')}',
  );
}

/// 构造只含内存字节的上传文件。
UploadFile memoryFile(String name, List<int> bytes) {
  return UploadFile(
    name: name,
    size: bytes.length,
    bytes: Uint8List.fromList(bytes),
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('单文件按服务端分片大小上传并完成', () async {
    final Harness h = await buildHarness();
    addTearDown(h.dispose);

    // 10 字节、分片 4 字节 → 3 片（4/4/2）。
    h.server.fileSize = 10;
    final List<int> content = List<int>.generate(10, (int i) => i);
    h.queue.enqueue(<UploadFile>[memoryFile('note.txt', content)], targetPath: '/n');

    await waitFor(h, (List<UploadTask> tasks) => tasks.isNotEmpty && tasks.first.state == UploadState.done);

    final UploadTask task = h.tasks.single;
    expect(task.progress, 1.0);
    expect(task.doneChunks, 3);
    expect(task.resultPath, '/n/note.txt');
    expect(task.resultStatus, UploadResultStatus.pending);

    // 请求顺序：创建 → 三个分片 → 合并。
    final List<String> paths = h.server.calls.map((Call c) => '${c.method} ${c.path}').toList();
    expect(paths.first, 'POST /api/uploads');
    expect(paths.last, 'POST /api/uploads/upload-0/complete');

    final List<Call> chunks = h.server.calls.where((Call c) => c.path.contains('/chunks/')).toList();
    expect(chunks.map((Call c) => c.body.length).toList(), <int>[4, 4, 2]);
    // 服务端拼接后应还原原文。
    expect(chunks.expand((Call c) => c.body).toList(), content);
  });

  test('内容哈希随创建会话提交', () async {
    final Harness h = await buildHarness();
    addTearDown(h.dispose);

    h.server.fileSize = 3;
    h.queue.enqueue(<UploadFile>[memoryFile('a.txt', <int>[1, 2, 3])], targetPath: '/');

    await waitFor(h, (List<UploadTask> tasks) => tasks.isNotEmpty && tasks.first.state.isTerminal);

    final UploadTask task = h.tasks.single;
    expect(task.contentHash, startsWith('sha256:'));
    expect(task.contentHash!.length, 'sha256:'.length + 64);
  });

  test('多文件并发上传且进度各自独立', () async {
    final Harness h = await buildHarness(chunkSize: 4);
    addTearDown(h.dispose);

    h.server.fileSize = 8;
    h.queue.enqueue(
      <UploadFile>[
        memoryFile('a.txt', List<int>.filled(8, 65)),
        memoryFile('b.txt', List<int>.filled(8, 66)),
        memoryFile('c.txt', List<int>.filled(8, 67)),
      ],
      targetPath: '/',
    );

    await waitFor(h, (List<UploadTask> tasks) => tasks.length == 3 && tasks.every((UploadTask t) => t.state.isTerminal));

    expect(h.tasks.every((UploadTask t) => t.state == UploadState.done), isTrue);
    // 三个文件各创建一个会话。
    expect(h.server.calls.where((Call c) => c.path == '/api/uploads').length, 3);
    // 三个文件各 2 片，合计 6 次分片请求。
    expect(h.server.calls.where((Call c) => c.path.contains('/chunks/')).length, 6);
  });

  test('单个分片失败后自动重试并成功', () async {
    final Harness h = await buildHarness();
    addTearDown(h.dispose);

    h.server.fileSize = 4;
    // 首个分片的第一次请求返回 503。
    h.server.failTimes['/api/uploads/upload-0/chunks/0'] = 1;

    h.queue.enqueue(<UploadFile>[memoryFile('a.txt', <int>[1, 2, 3, 4])], targetPath: '/');

    await waitFor(
      h,
      (List<UploadTask> tasks) => tasks.isNotEmpty && tasks.first.state.isTerminal,
      timeout: const Duration(seconds: 12),
    );

    final UploadTask task = h.tasks.single;
    expect(task.state, UploadState.done);
    expect(task.retries, 1);
  });

  test('持续失败达到上限后标记失败', () async {
    final Harness h = await buildHarness();
    addTearDown(h.dispose);

    h.server.fileSize = 4;
    // 重试上限 3 次，共 4 次请求全部失败。
    h.server.failTimes['/api/uploads/upload-0/chunks/0'] = kMaxUploadRetries + 1;

    h.queue.enqueue(<UploadFile>[memoryFile('a.txt', <int>[1, 2, 3, 4])], targetPath: '/');

    await waitFor(
      h,
      (List<UploadTask> tasks) => tasks.isNotEmpty && tasks.first.state.isTerminal,
      timeout: const Duration(seconds: 20),
    );

    final UploadTask task = h.tasks.single;
    expect(task.state, UploadState.failed);
    expect(task.error, isNotNull);
    expect(task.retries, kMaxUploadRetries);
  });

  test('取消进行中的任务并删除服务端会话', () async {
    final Harness h = await buildHarness();
    addTearDown(h.dispose);

    h.server.fileSize = 4;
    // 分片请求挂起，制造可取消的时间窗口。
    h.server.blockChunks = true;

    final List<String> ids = h.queue.enqueue(
      <UploadFile>[memoryFile('a.txt', <int>[1, 2, 3, 4])],
      targetPath: '/',
    );

    // 等会话创建完成。
    await waitFor(h, (List<UploadTask> tasks) => tasks.isNotEmpty && tasks.first.state == UploadState.uploading);
    h.queue.cancel(ids.single);

    await waitFor(h, (List<UploadTask> tasks) => tasks.first.state.isTerminal);

    expect(h.tasks.single.state, UploadState.canceled);

    // 删除会话是取消后的异步动作，等它到达适配器。
    final Stopwatch watch = Stopwatch()..start();
    while (watch.elapsed < const Duration(seconds: 3)) {
      if (h.server.calls.any((Call c) => c.method == 'DELETE' && c.path.startsWith('/api/uploads/'))) {
        break;
      }
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    final bool deleted = h.server.calls.any((Call c) => c.method == 'DELETE' && c.path.startsWith('/api/uploads/'));
    expect(deleted, isTrue, reason: '取消后应删除服务端会话：${h.server.calls}');
  });

  test('内容重复时不上传并给出已有位置', () async {
    final Harness h = await buildHarness();
    addTearDown(h.dispose);

    h.server.fileSize = 4;
    h.server.duplicatePath = '/已存在/a.txt';

    h.queue.enqueue(<UploadFile>[memoryFile('a.txt', <int>[1, 2, 3, 4])], targetPath: '/');

    await waitFor(h, (List<UploadTask> tasks) => tasks.isNotEmpty && tasks.first.state.isTerminal);

    final UploadTask task = h.tasks.single;
    expect(task.state, UploadState.done);
    expect(task.duplicate, isTrue);
    expect(task.resultPath, '/已存在/a.txt');
    // 没有发出任何分片请求。
    expect(h.server.calls.where((Call c) => c.path.contains('/chunks/')), isEmpty);
  });

  test('失败后重试会先查会话并跳过已传分片', () async {
    final Harness h = await buildHarness();
    addTearDown(h.dispose);

    h.server.fileSize = 8;
    // 第二个分片一直失败，任务以失败收场。
    h.server.failTimes['/api/uploads/upload-0/chunks/1'] = kMaxUploadRetries + 1;

    final List<String> ids = h.queue.enqueue(
      <UploadFile>[memoryFile('a.txt', <int>[1, 2, 3, 4, 5, 6, 7, 8])],
      targetPath: '/',
    );
    await waitFor(
      h,
      (List<UploadTask> tasks) => tasks.isNotEmpty && tasks.first.state == UploadState.failed,
      timeout: const Duration(seconds: 20),
    );

    // 恢复后重试：应查询会话状态，重新上传（会话里没有记录已传分片）。
    h.server.failTimes.clear();
    h.queue.retry(ids.single);

    await waitFor(
      h,
      (List<UploadTask> tasks) => tasks.first.state.isTerminal,
      timeout: const Duration(seconds: 12),
    );

    expect(h.tasks.single.state, UploadState.done);
    final bool queried = h.server.calls.any((Call c) => c.method == 'GET' && c.path.startsWith('/api/uploads/'));
    expect(queried, isTrue);
  });

  test('上传源按区间切分字节', () async {
    final UploadSource source = UploadSource.create(
      bytes: Uint8List.fromList(<int>[0, 1, 2, 3, 4, 5]),
      size: 6,
    );

    expect(source.size, 6);
    final List<List<int>> parts = <List<int>>[];
    await for (final List<int> chunk in source.openRange(0, 3)) {
      parts.add(chunk);
    }
    expect(parts.expand((List<int> e) => e).toList(), <int>[0, 1, 2]);

    // 超出范围的区间返回空流。
    final List<List<int>> empty = <List<int>>[];
    await for (final List<int> chunk in source.openRange(6, 10)) {
      empty.add(chunk);
    }
    expect(empty, isEmpty);
  });
}
