import 'local_directory.dart';

/// Web 端由浏览器接管下载、文件选择走 blob，没有本地目录概念。
bool get supportsDirectoryTransfer => false;

Future<UploadDirectory?> pickUploadDirectory() async {
  throw UnsupportedError('Web 端不支持选择文件夹');
}

Future<DownloadDirectory?> pickDownloadDirectory() async {
  throw UnsupportedError('Web 端不支持选择保存目录');
}
