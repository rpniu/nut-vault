import 'dart:async';

import 'package:flutter/services.dart';

/// Android 端通过 SAF（Storage Access Framework）读写用户选中的目录。
///
/// Android 11 起不能按路径读写任意目录，必须由用户用系统选择器授权一棵目录树，
/// 再用 DocumentsContract 在树内创建目录与文件。桌面端按路径直接读写，不走这里。
class AndroidDirectory {
  const AndroidDirectory._();

  static const MethodChannel _channel = MethodChannel('nutvault/save');

  /// 原生调用超时：进程被杀后回调会丢失，避免 Future 永久挂起。
  static const Duration _timeout = Duration(minutes: 10);

  static Future<Map<Object?, Object?>> _invoke(String method, Map<String, Object> args) async {
    try {
      final Map<Object?, Object?>? reply =
          await _channel.invokeMapMethod<Object?, Object?>(method, args).timeout(_timeout);
      return reply ?? const <Object?, Object?>{};
    } on TimeoutException {
      throw PlatformException(code: 'directory_timeout', message: '目录操作超时，请重试');
    }
  }

  /// 弹系统目录选择器，返回授权目录树的 URI；用户取消返回 null。
  static Future<String?> pickTree() async {
    final Map<Object?, Object?> reply = await _invoke('pickTree', const <String, Object>{});
    if (reply['ok'] != true) return null;
    final Object? uri = reply['uri'];
    return uri is String && uri.isNotEmpty ? uri : null;
  }

  /// 把目录树整棵复制到 [destDir]，保留相对结构，供上传队列按路径分片读取。
  ///
  /// 返回复制到的文件数与字节数。
  static Future<({int files, int bytes})> copyTreeToCache({
    required String treeUri,
    required String destDir,
  }) async {
    final Map<Object?, Object?> reply = await _invoke('copyTreeToCache', <String, Object>{
      'treeUri': treeUri,
      'destDir': destDir,
    });
    if (reply['ok'] != true) {
      throw PlatformException(code: 'copy_failed', message: '读取所选目录失败');
    }
    return (
      files: (reply['files'] as num?)?.toInt() ?? 0,
      bytes: (reply['bytes'] as num?)?.toInt() ?? 0,
    );
  }

  /// 把本地文件写入目录树内的 [relativeDir]/[fileName]。
  ///
  /// 缺失的中间目录会逐级创建；同名文件由系统决定是否覆盖，位置由系统返回。
  static Future<String> saveIntoTree({
    required String treeUri,
    required String relativeDir,
    required String fileName,
    required String mime,
    required String sourcePath,
  }) async {
    final Map<Object?, Object?> reply = await _invoke('saveIntoTree', <String, Object>{
      'treeUri': treeUri,
      'relativeDir': relativeDir,
      'fileName': fileName,
      'mime': mime,
      'sourcePath': sourcePath,
    });
    final Object? location = reply['location'];
    if (reply['ok'] != true || location is! String || location.isEmpty) {
      throw PlatformException(code: 'save_failed', message: '写入所选目录失败');
    }
    return location;
  }
}
