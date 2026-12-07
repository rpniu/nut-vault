import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

import 'upload_source_stub.dart' if (dart.library.io) 'upload_source_io.dart' as platform;

/// 上传数据源。
///
/// 桌面与移动端按路径分片读取，Web 端使用内存中的字节，避免把整个文件
/// 读入内存（决策 73 的 5 MB 分片）。
abstract class UploadSource {
  /// 供实现类调用的生成式构造函数。
  const UploadSource();

  /// 总字节数。
  int get size;

  /// 读取 `[start, end)` 区间，供分片上传使用。
  Stream<List<int>> openRange(int start, int end);

  /// 内容 SHA-256，格式为 `sha256:<64 位十六进制>`。
  ///
  /// 服务端用它在创建会话时判重（决策 9）。读取失败时由调用方降级为不传哈希。
  Future<String> hash() async {
    final _DigestSink sink = _DigestSink();
    final ByteConversionSink input = sha256.startChunkedConversion(sink);
    await for (final List<int> chunk in openRange(0, size)) {
      input.add(chunk);
    }
    input.close();

    final Digest? digest = sink.value;
    if (digest == null) throw StateError('内容哈希计算未产生结果');
    return 'sha256:$digest';
  }

  /// 从文件路径或内存字节构造数据源。
  factory UploadSource.create({String? path, Uint8List? bytes, int? size}) {
    if (bytes != null) return BytesUploadSource(bytes);
    if (path != null && path.isNotEmpty) {
      return platform.fileSource(path, size ?? 0);
    }
    throw ArgumentError('上传源需要文件路径或字节内容');
  }
}

/// 内存中的数据源，用于 Web 端。
class BytesUploadSource extends UploadSource {
  const BytesUploadSource(this.bytes);

  final Uint8List bytes;

  @override
  int get size => bytes.length;

  @override
  Stream<List<int>> openRange(int start, int end) {
    final int from = start.clamp(0, size);
    final int to = end.clamp(0, size);
    if (from >= to) return const Stream<List<int>>.empty();
    return Stream<List<int>>.value(Uint8List.sublistView(bytes, from, to));
  }

  @override
  Future<String> hash() async {
    return 'sha256:${sha256.convert(bytes)}';
  }
}

/// 收集分块转换结果的简单 sink。
class _DigestSink implements Sink<Digest> {
  Digest? value;

  @override
  void add(Digest data) => value = data;

  @override
  void close() {}
}
