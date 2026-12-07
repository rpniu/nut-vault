import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// Android 端把文件写入「下载」目录或用户自选位置。
///
/// 文件先由客户端下到临时目录，再交给原生层复制，避免大文件读入内存。
class AndroidSaver {
  const AndroidSaver();

  static const MethodChannel _channel = MethodChannel('nutvault/save');

  /// 当前平台是否支持这套落位方式。
  bool get available => defaultTargetPlatform == TargetPlatform.android;

  /// 写入公共下载目录，返回展示用位置（如 `Download/a.png`）。
  ///
  /// Android 10 以下退回应用专属目录，返回绝对路径。
  Future<String> saveToDownloads({
    required String sourcePath,
    required String fileName,
    required String mime,
  }) async {
    final Map<Object?, Object?> reply = await _channel.invokeMapMethod<Object?, Object?>(
          'saveToDownloads',
          <String, Object>{
            'sourcePath': sourcePath,
            'fileName': fileName,
            'mime': mime,
          },
        ) ??
        const <Object?, Object?>{};

    final Object? location = reply['location'];
    if (location is String && location.isNotEmpty) return location;
    throw PlatformException(code: 'save_failed', message: '未能写入下载目录');
  }

  /// 弹系统文件选择器让用户指定位置。
  ///
  /// 用户取消时返回 null。
  Future<String?> saveAs({
    required String sourcePath,
    required String fileName,
    required String mime,
  }) async {
    final Map<Object?, Object?> reply = await _channel.invokeMapMethod<Object?, Object?>(
          'saveAs',
          <String, Object>{
            'sourcePath': sourcePath,
            'fileName': fileName,
            'mime': mime,
          },
        ) ??
        const <Object?, Object?>{};

    if (reply['ok'] != true) return null;
    final Object? location = reply['location'];
    return location is String && location.isNotEmpty ? location : '所选位置';
  }
}
