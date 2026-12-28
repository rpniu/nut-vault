import 'dart:io';

import 'package:flutter/services.dart';

/// 用系统默认应用打开本地文件。
///
/// Android 走原生通道（FileProvider + ACTION_VIEW），桌面端交给系统命令。
/// 打开失败时抛 [SystemOpenException]，message 可直接展示。
class SystemOpenException implements Exception {
  const SystemOpenException(this.message);

  final String message;

  @override
  String toString() => message;
}

const MethodChannel _channel = MethodChannel('nutvault/save');

/// 用系统默认应用打开 [path]；[mime] 仅 Android 用于匹配可处理的应⽤。
Future<void> openWithSystemApp({required String path, String? mime}) async {
  if (!await File(path).exists()) {
    throw const SystemOpenException('文件不存在，无法打开');
  }
  try {
    if (Platform.isAndroid) {
      final Map<Object?, Object?>? result = await _channel
          .invokeMapMethod<Object?, Object?>('openFile', <String, Object?>{
        'path': path,
        'mime': (mime == null || mime.isEmpty) ? 'application/octet-stream' : mime,
      })
          .timeout(const Duration(seconds: 10));
      if (result == null || result['ok'] != true) {
        throw const SystemOpenException('系统没有可打开该文件的应用');
      }
      return;
    }
    if (Platform.isWindows) {
      // 空标题参数避免带引号的路径被 start 当成窗口标题。
      final ProcessResult result = await Process.run('cmd', <String>['/c', 'start', '', path]);
      if (result.exitCode != 0) {
        throw SystemOpenException('无法打开文件：${result.stderr}'.trim());
      }
      return;
    }
    if (Platform.isMacOS) {
      final ProcessResult result = await Process.run('open', <String>[path]);
      if (result.exitCode != 0) {
        throw SystemOpenException('无法打开文件：${result.stderr}'.trim());
      }
      return;
    }
    final ProcessResult result = await Process.run('xdg-open', <String>[path]);
    if (result.exitCode != 0) {
      throw SystemOpenException('无法打开文件：${result.stderr}'.trim());
    }
  } on SystemOpenException {
    rethrow;
  } on PlatformException catch (error) {
    throw SystemOpenException(error.message ?? '无法用系统应用打开');
  } on MissingPluginException {
    throw const SystemOpenException('当前平台暂不支持用系统应用打开');
  } on ProcessException catch (error) {
    throw SystemOpenException('无法打开文件：${error.message}');
  }
}
