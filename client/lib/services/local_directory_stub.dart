import 'local_directory.dart';

/// 不支持目录传输的平台兜底：能力关闭，选择入口直接抛错。
bool get supportsDirectoryTransfer => false;

Future<UploadDirectory?> pickUploadDirectory() async {
  throw UnsupportedError('当前平台不支持选择文件夹');
}

Future<DownloadDirectory?> pickDownloadDirectory() async {
  throw UnsupportedError('当前平台不支持选择保存目录');
}
