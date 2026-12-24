import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nutvault/core/prefs.dart';
import 'package:nutvault/models/resource.dart';
import 'package:nutvault/services/api_service.dart';

import '../support/mock_api.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Prefs prefs;

  setUp(() async {
    prefs = await buildTestPrefs();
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
