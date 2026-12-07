import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nutvault/core/prefs.dart';
import 'package:nutvault/models/resource.dart';
import 'package:nutvault/services/api_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 按请求返回预设响应的 HTTP 适配器。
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

Map<String, Object> tokenPayload({String access = 'access-1', String refresh = 'refresh-1'}) {
  return <String, Object>{
    'access_token': access,
    'refresh_token': refresh,
    'expires_in': 900,
    'user': <String, Object>{'id': 1, 'username': 'admin', 'role': 'admin'},
  };
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Prefs prefs;

  setUp(() async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    prefs = Prefs(await SharedPreferences.getInstance());
  });

  test('normalizeBaseUrl 去掉末尾斜杠', () {
    expect(ApiService.normalizeBaseUrl('http://a:8080/'), 'http://a:8080');
    expect(ApiService.normalizeBaseUrl('  http://a:8080  '), 'http://a:8080');
    expect(ApiService.normalizeBaseUrl('http://a:8080'), 'http://a:8080');
  });

  test('login 保存令牌与用户', () async {
    final ApiService api = ApiService(prefs);
    api.useHttpClientAdapter(
      MockAdapter((RequestOptions options) async {
        expect(options.path, '/api/auth/login');
        return jsonBody(tokenPayload(), 200);
      }),
    );

    final user = await api.login('admin', 'secret');
    expect(user.username, 'admin');
    expect(user.isAdmin, isTrue);
    expect(prefs.accessToken, 'access-1');
    expect(prefs.refreshToken, 'refresh-1');
    expect(prefs.user?.username, 'admin');
  });

  test('login 失败抛出服务端文案', () async {
    final ApiService api = ApiService(prefs);
    api.useHttpClientAdapter(
      MockAdapter((RequestOptions options) async {
        return jsonBody(<String, Object>{'error': '用户名或密码错误'}, 401);
      }),
    );

    await expectLater(
      api.login('admin', 'bad'),
      throwsA(
        isA<ApiException>().having((ApiException e) => e.message, 'message', '用户名或密码错误'),
      ),
    );
    expect(prefs.accessToken, isNull);
  });

  test('401 触发续期并重试成功', () async {
    await prefs.saveSession(
      AuthTokens(
        accessToken: 'expired',
        refreshToken: 'refresh-1',
        user: const User(id: 1, username: 'admin', role: 'admin'),
      ),
    );

    final ApiService api = ApiService(prefs);
    api.useHttpClientAdapter(
      MockAdapter((RequestOptions options) async {
        if (options.path == '/api/auth/refresh') {
          return jsonBody(tokenPayload(access: 'access-2', refresh: 'refresh-2'), 200);
        }
        final String auth = options.headers['Authorization'] as String? ?? '';
        if (auth == 'Bearer expired') {
          return jsonBody(<String, Object>{'error': '登录已失效'}, 401);
        }
        return jsonBody(<String, Object>{'ok': true}, 200);
      }),
    );

    final Object? result = await api.get('/api/resources');
    expect(result, <String, Object>{'ok': true});
    expect(prefs.accessToken, 'access-2');
    expect(prefs.refreshToken, 'refresh-2');
  });

  test('续期失败抛 AuthExpiredException 并清空登录态', () async {
    await prefs.saveSession(
      AuthTokens(
        accessToken: 'expired',
        refreshToken: 'refresh-1',
        user: const User(id: 1, username: 'admin', role: 'admin'),
      ),
    );

    final ApiService api = ApiService(prefs);
    api.useHttpClientAdapter(
      MockAdapter((RequestOptions options) async {
        if (options.path == '/api/auth/refresh') {
          return jsonBody(<String, Object>{'error': '登录已失效'}, 401);
        }
        return jsonBody(<String, Object>{'error': '登录已失效'}, 401);
      }),
    );

    await expectLater(api.get('/api/resources'), throwsA(isA<AuthExpiredException>()));
    expect(prefs.accessToken, isNull);
    expect(prefs.refreshToken, isNull);
  });

  test('并发 401 只续期一次', () async {
    await prefs.saveSession(
      AuthTokens(
        accessToken: 'expired',
        refreshToken: 'refresh-1',
        user: const User(id: 1, username: 'admin', role: 'admin'),
      ),
    );

    int refreshCalls = 0;
    final ApiService api = ApiService(prefs);
    api.useHttpClientAdapter(
      MockAdapter((RequestOptions options) async {
        if (options.path == '/api/auth/refresh') {
          refreshCalls++;
          await Future<void>.delayed(const Duration(milliseconds: 20));
          return jsonBody(tokenPayload(access: 'access-2'), 200);
        }
        final String auth = options.headers['Authorization'] as String? ?? '';
        if (auth == 'Bearer expired') {
          return jsonBody(<String, Object>{'error': '登录已失效'}, 401);
        }
        return jsonBody(<String, Object>{'ok': true}, 200);
      }),
    );

    final List<Object?> results = await Future.wait(<Future<Object?>>[
      api.get('/api/resources'),
      api.get('/api/resources'),
    ]);

    expect(results, hasLength(2));
    expect(refreshCalls, 1);
  });

  test('无 refresh token 时 401 直接抛登录过期', () async {
    final ApiService api = ApiService(prefs);
    api.useHttpClientAdapter(
      MockAdapter((RequestOptions options) async {
        return jsonBody(<String, Object>{'error': '未认证'}, 401);
      }),
    );

    await expectLater(api.get('/api/resources'), throwsA(isA<AuthExpiredException>()));
  });

  test('health 解析服务端信息', () async {
    final ApiService api = ApiService(prefs);
    api.useHttpClientAdapter(
      MockAdapter((RequestOptions options) async {
        return jsonBody(<String, Object>{
          'status': 'ok',
          'version': '0.1.0',
          'resource_count': 12,
          'pending_count': 3,
          'max_upload_bytes': 2147483648,
          'chunk_size': 5242880,
        }, 200);
      }),
    );

    final health = await api.health();
    expect(health.resourceCount, 12);
    expect(health.pendingCount, 3);
    expect(health.chunkSize, 5242880);
  });
}
