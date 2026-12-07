import 'upload_source.dart';

/// Web 端没有本地文件路径，此实现不应被调用。
UploadSource fileSource(String path, int size) {
  throw UnsupportedError('当前平台不支持按路径读取文件，请使用字节内容上传');
}
