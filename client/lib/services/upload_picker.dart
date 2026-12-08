import 'package:flutter/foundation.dart';

import 'upload_service.dart';

/// 选择器给出的一个条目：只保留上传需要的字段，便于替换与测试。
class PickedEntry {
  const PickedEntry({
    required this.name,
    this.path,
    required this.reportedLength,
    required this.readLength,
    required this.readBytes,
  });

  final String name;

  /// 本地路径；Web 端与部分移动端来源为 null。
  final String? path;

  /// 原生选择器报告的长度，不做 I/O；未报告时为 null。
  final int? reportedLength;

  /// 回退到磁盘读取长度；读不到时返回 null 或抛异常。
  final Future<int?> Function() readLength;

  /// 读入内存，仅在没有本地路径时使用。
  final Future<Uint8List> Function() readBytes;
}

/// 一次文件选择的结果。
class PickedUploads {
  const PickedUploads({required this.files, required this.skipped});

  final List<UploadFile> files;

  /// 因大小未知或为空而跳过的条目名，由调用方提示。
  final List<String> skipped;
}

/// 把选择器条目转成上传文件。
///
/// 大小优先用原生选择器报告的值；它为 null 时必须回退到磁盘读取，
/// 否则会把大小未知的文件按 0 字节提交，被服务端判为「文件大小必须大于 0」。
/// 选中目录时读取长度会抛异常，与空文件一起跳过，交给调用方提示。
Future<PickedUploads> resolvePickedEntries(List<PickedEntry> entries) async {
  final List<UploadFile> files = <UploadFile>[];
  final List<String> skipped = <String>[];

  for (final PickedEntry entry in entries) {
    final String? path = entry.path;
    // Web 端只有 blob，移动端部分来源也没有本地路径，只能读入内存。
    Uint8List? bytes;
    if (kIsWeb || path == null) {
      bytes = await entry.readBytes();
    }

    int? size = entry.reportedLength ?? bytes?.length;
    if (size == null) {
      try {
        size = await entry.readLength();
      } on Object {
        // 选中目录或磁盘读不到长度时无法上传。
        size = null;
      }
    }

    if (size == null || size <= 0) {
      skipped.add(entry.name);
      continue;
    }

    files.add(UploadFile(name: entry.name, size: size, path: path, bytes: bytes));
  }

  return PickedUploads(files: files, skipped: skipped);
}
