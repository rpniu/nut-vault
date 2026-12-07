import 'dart:io';

import 'upload_source.dart';

/// 构造按路径读取的数据源（桌面与移动端）。
UploadSource fileSource(String path, int size) {
  return FileUploadSource(path, size);
}

/// 基于本地文件的数据源，按区间流式读取。
class FileUploadSource extends UploadSource {
  const FileUploadSource(this.path, this.size);

  final String path;

  @override
  final int size;

  @override
  Stream<List<int>> openRange(int start, int end) {
    final int from = start.clamp(0, size);
    final int to = end.clamp(0, size);
    if (from >= to) return const Stream<List<int>>.empty();
    return File(path).openRead(from, to);
  }
}
