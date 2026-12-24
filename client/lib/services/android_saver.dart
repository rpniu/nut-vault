import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// Android 端把文件写入「下载」目录或用户自选位置。
///
/// 文件先由客户端下到临时目录，再交给原生层复制，避免大文件读入内存。
class AndroidSaver {
  const AndroidSaver();

  static const MethodChannel _channel = MethodChannel('nutvault/save');

  /// 原生调用超时。
  ///
  /// 进程被杀后原生层的回调丢失，MethodChannel 的 Future 永不完成；
  /// 兜底超时避免下载按钮永久转圈。
  static const Duration _timeout = Duration(minutes: 3);

  /// 当前平台是否支持这套落位方式。
  bool get available => defaultTargetPlatform == TargetPlatform.android;

  Future<Map<Object?, Object?>> _invoke(String method, Map<String, Object> args) async {
    try {
      final Map<Object?, Object?>? reply =
          await _channel.invokeMapMethod<Object?, Object?>(method, args).timeout(_timeout);
      return reply ?? const <Object?, Object?>{};
    } on TimeoutException {
      throw PlatformException(code: 'save_timeout', message: '保存超时，请重试');
    }
  }

  /// 写入公共下载目录，返回展示用位置（如 `Download/a.png`）。
  ///
  /// Android 10 以下退回应用专属目录，返回绝对路径。
  Future<String> saveToDownloads({
    required String sourcePath,
    required String fileName,
    required String mime,
  }) async {
    final Map<Object?, Object?> reply = await _invoke('saveToDownloads', <String, Object>{
      'sourcePath': sourcePath,
      'fileName': fileName,
      'mime': mime,
    });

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
    final Map<Object?, Object?> reply = await _invoke('saveAs', <String, Object>{
      'sourcePath': sourcePath,
      'fileName': fileName,
      'mime': mime,
    });

    if (reply['ok'] != true) return null;
    final Object? location = reply['location'];
    return location is String && location.isNotEmpty ? location : '所选位置';
  }

  /// 唤起系统「下载」或文件管理器，方便用户直接找到并打开已保存的安装包。
  Future<bool> openDownloads() async {
    if (!available) return false;
    final Map<Object?, Object?> reply = await _invoke('openDownloads', const <String, Object>{});
    return reply['ok'] == true;
  }
}
