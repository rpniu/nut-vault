import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:nutvault/core/prefs.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 按请求返回预设响应的 HTTP 适配器，测试用。
class MockAdapter implements HttpClientAdapter {
  MockAdapter(this.handle);

  final Future<ResponseBody> Function(RequestOptions options) handle;

  /// 记录每个路径被请求的次数。
  final Map<String, int> calls = <String, int>{};

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) {
    calls[options.path] = (calls[options.path] ?? 0) + 1;
    return handle(options);
  }

  @override
  void close({bool force = false}) {}
}

/// 构造 JSON 响应。
ResponseBody jsonBody(Object data, int statusCode) {
  return ResponseBody.fromString(
    jsonEncode(data),
    statusCode,
    headers: <String, List<String>>{
      Headers.contentTypeHeader: <String>[Headers.jsonContentType],
    },
  );
}

/// 构造登录成功的响应体。
Map<String, Object> tokenPayload({String access = 'access-1', String refresh = 'refresh-1'}) {
  return <String, Object>{
    'access_token': access,
    'refresh_token': refresh,
    'expires_in': 900,
    'user': <String, Object>{'id': 1, 'username': 'admin', 'role': 'admin'},
  };
}

/// 构造空的本地存储。
Future<Prefs> buildTestPrefs([Map<String, Object>? initial]) async {
  SharedPreferences.setMockInitialValues(initial ?? <String, Object>{});
  return Prefs(await SharedPreferences.getInstance());
}
