import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

const MethodChannel _channel = MethodChannel('nutvault/save');

/// 双击返回退回后台。
///
/// Android 上直接调用 [SystemNavigator.pop] 会销毁 Activity 并重建 Flutter 引擎，
/// 重开时易出现长时间白屏、卡死或黑屏；因此调用原生 `moveTaskToBack(true)`，
/// 保持 Activity 处于后台暂停态，再次打开即可秒恢复。
Future<void> exitToBackground() async {
  if (!kIsWeb && defaultTargetPlatform == TargetPlatform.android) {
    try {
      await _channel.invokeMethod<bool>('moveToBackground');
      return;
    } on MissingPluginException {
      // 测试环境或未注册原生通道时回退到系统默认退出。
    } on PlatformException {
      // 原生调用异常时回退到系统默认退出。
    }
  }
  await SystemNavigator.pop();
}
