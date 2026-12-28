import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';

import '../core/prefs.dart';
import '../models/resource.dart';

/// 接口错误。
///
/// 服务端的错误体为 `{"error": "..."}`，这里取出文案与状态码供界面展示。
class ApiException implements Exception {
  ApiException(
    this.message, {
    this.statusCode,
    this.payload,
    this.isNetworkError = false,
  });

  final String message;
  final int? statusCode;
  final Map<String, dynamic>? payload;

  /// 是否为连接失败或超时等网络层错误，便于页面与侧栏目录树同步进入断联态。
  final bool isNetworkError;

  @override
  String toString() => message;
}

/// 登录态失效：续期失败或未登录，界面据此跳回登录页。
class AuthExpiredException extends ApiException {
  AuthExpiredException([super.message = '登录已过期，请重新登录'])
      : super(statusCode: 401);
}

/// 与服务端通信的唯一入口。
///
/// 请求自动带上 access token；遇到 401 时用 refresh token 续期并重试一次，
/// 并发请求同时 401 只续期一次。续期失败清空登录态并抛 [AuthExpiredException]。
class ApiService {
  ApiService(this._prefs)
      : _dio = Dio(
          BaseOptions(
            baseUrl: _prefs.serverUrl,
            connectTimeout: const Duration(seconds: 10),
            sendTimeout: const Duration(seconds: 30),
            receiveTimeout: const Duration(seconds: 60),
          ),
        ),
        _refreshDio = Dio(
          BaseOptions(
            baseUrl: _prefs.serverUrl,
            connectTimeout: const Duration(seconds: 3),
            sendTimeout: const Duration(seconds: 3),
            receiveTimeout: const Duration(seconds: 4),
          ),
        ) {
    _dio.interceptors.add(_authInterceptor());
  }

  final Prefs _prefs;
  final Dio _dio;

  /// 续期专用：不带拦截器，避免续期请求自身触发续期。
  final Dio _refreshDio;

  Future<bool>? _refreshing;

  /// 暴露给测试替换 HTTP 适配器。
  Dio get dio => _dio;

  /// 测试用：两个 dio 实例都替换为指定的 HTTP 适配器。
  void useHttpClientAdapter(HttpClientAdapter adapter) {
    _dio.httpClientAdapter = adapter;
    _refreshDio.httpClientAdapter = adapter;
  }

  void close() {
    _dio.close(force: true);
    _refreshDio.close(force: true);
  }

  /// 切换服务端地址，设置页保存后调用。
  void updateServerUrl(String url) {
    final String normalized = normalizeBaseUrl(url);
    _dio.options.baseUrl = normalized;
    _refreshDio.options.baseUrl = normalized;
  }

  /// 去掉末尾斜杠，避免与接口路径拼成双斜杠。
  static String normalizeBaseUrl(String url) {
    final String trimmed = url.trim();
    if (trimmed.endsWith('/')) {
      return trimmed.substring(0, trimmed.length - 1);
    }
    return trimmed;
  }

  // ---------------------------------------------------------------- 通用

  /// 当前服务端地址，用于拼接图片等资源 URL。
  String get baseUrl => _dio.options.baseUrl;

  /// 缩略图 URL，供 Image.network 使用。
  String thumbnailUrl(String id, {int width = 256}) {
    return '$baseUrl/api/resources/$id/thumb?w=$width';
  }

  /// 文件内容 URL。
  String fileUrl(String id) => '$baseUrl/api/resources/$id/file';

  /// 申请短时效签名播放 URL（docs/API.md「POST /api/resources/{id}/file-ticket」）。
  /// 供 Web 端 `<video>` / `<audio>` 在无法携带 Bearer 头时流式分段播放。
  Future<String> fileTicketUrl(String id) async {
    try {
      final Response<dynamic> response = await _dio.post<dynamic>('/api/resources/$id/file-ticket');
      final Map<String, dynamic> map = response.data as Map<String, dynamic>;
      final String relative = map['url'] as String? ?? '';
      return '$baseUrl$relative';
    } on DioException catch (err) {
      throw toApiException(err);
    }
  }

  /// 列表查询（决策 39、40、51）。
  ///
  /// 传入 [query] 时按搜索处理，服务端会忽略 [path]；否则按目录浏览。
  Future<ResourcePage> listResources({
    String path = '/',
    String? query,
    String sort = 'name',
    String order = 'asc',
    String? cursor,
    int limit = 50,
  }) async {
    final String? trimmedQuery = query?.trim();
    final bool searching = trimmedQuery != null && trimmedQuery.isNotEmpty;

    try {
      final Response<dynamic> response = await _withHardTimeout(
        const Duration(seconds: 3),
        (CancelToken token) => _dio.get<dynamic>(
          '/api/resources',
          queryParameters: <String, dynamic>{
            if (!searching) 'path': path,
            if (searching) 'q': trimmedQuery,
            'sort': sort,
            'order': order,
            'limit': limit,
            if (cursor != null && cursor.isNotEmpty) 'cursor': cursor,
          },
          cancelToken: token,
        ),
      );
      return ResourcePage.fromJson(response.data as Map<String, dynamic>);
    } on DioException catch (err) {
      throw toApiException(err);
    }
  }

  /// 读取文件字节，支持 Range（决策 19、27）。
  Future<Uint8List> fetchBytes(String id, {int? start, int? end}) async {
    try {
      final Response<List<int>> response = await _dio.get<List<int>>(
        '/api/resources/$id/file',
        options: Options(
          responseType: ResponseType.bytes,
          // 大文件字节流读取允许更长接收时间，避免覆盖短超时的全局配置。
          receiveTimeout: const Duration(seconds: 60),
          headers: <String, dynamic>{
            if (start != null) 'Range': 'bytes=$start-${end ?? ''}',
          },
        ),
      );
      return Uint8List.fromList(response.data ?? const <int>[]);
    } on DioException catch (err) {
      throw toApiException(err);
    }
  }

  /// 读取纯文本内容，默认取前 2 MB（决策 65）。
  Future<String> fetchText(String id, {int maxBytes = 2 * 1024 * 1024}) async {
    final Uint8List bytes = await fetchBytes(id, start: 0, end: maxBytes - 1);
    return utf8.decode(bytes, allowMalformed: true);
  }

  /// 压缩包密码请求头；密码为空时返回空映射。
  ///
  /// 密码走请求头而不是查询串：查询串会进服务端访问日志与浏览器历史。
  static Map<String, String> archivePasswordHeader(String? password) {
    if (password == null || password.isEmpty) return const <String, String>{};
    return <String, String>{'X-Archive-Password': password};
  }

  /// 列出压缩包目录树；加密包未给密码时服务端返回 400「需要密码」（决策 19、22）。
  Future<ArchiveInfo> listArchive(String id, {String? password}) async {
    final dynamic data = await get(
      '/api/resources/$id/archive',
      headers: archivePasswordHeader(password),
    );
    return ArchiveInfo.fromJson(data as Map<String, dynamic>);
  }

  /// 压缩包内条目的内容 URL，供图片直接加载。
  ///
  /// 密码不拼进 URL，由调用方用 [archivePasswordHeader] 加到请求头。
  String archiveEntryUrl(String id, String entryPath) {
    final String query = Uri(queryParameters: <String, String>{'path': entryPath}).query;
    return '$baseUrl/api/resources/$id/archive/entry?$query';
  }

  /// 读取压缩包内文本条目的内容。
  Future<String> fetchArchiveEntryText(String id, String entryPath, {String? password}) async {
    try {
      final Response<List<int>> response = await _dio.get<List<int>>(
        '/api/resources/$id/archive/entry',
        queryParameters: <String, dynamic>{'path': entryPath},
        options: Options(
          responseType: ResponseType.bytes,
          receiveTimeout: const Duration(seconds: 60),
          headers: archivePasswordHeader(password),
        ),
      );
      return utf8.decode(response.data ?? const <int>[], allowMalformed: true);
    } on DioException catch (err) {
      throw toApiException(err);
    }
  }

  /// 资源详情。
  Future<Resource> getResource(String id) async {
    final dynamic data = await get('/api/resources/$id');
    return Resource.fromJson(data as Map<String, dynamic>);
  }

  /// 创建目录，缺失的父级一并创建。
  ///
  /// 上传接口要求目标目录已存在，客户端按目录结构批量上传前先补齐层级。
  Future<Resource> createDirectory(String path) async {
    try {
      final Response<dynamic> response = await _dio.post<dynamic>(
        '/api/resources/directories',
        data: <String, dynamic>{'path': path},
      );
      final Map<String, dynamic> data = response.data as Map<String, dynamic>;
      return Resource.fromJson(data['resource'] as Map<String, dynamic>);
    } on DioException catch (err) {
      throw toApiException(err);
    }
  }

  // ---------------------------------------------------------------- 密码托管

  /// 取出托管的密码密文；未托管时返回 null（决策 21、67）。
  Future<Map<String, dynamic>?> getSecret(String resourceId) async {
    try {
      final Response<dynamic> response = await _dio.get<dynamic>('/api/resources/$resourceId/secret');
      final Object? data = response.data;
      return data is Map<String, dynamic> ? data : null;
    } on DioException catch (err) {
      if (err.response?.statusCode == 404) return null;
      throw toApiException(err);
    }
  }

  /// 保存托管的密码密文，服务端只存密文。
  Future<void> putSecret(String resourceId, Map<String, dynamic> envelope) async {
    try {
      await _dio.put<void>('/api/resources/$resourceId/secret', data: envelope);
    } on DioException catch (err) {
      throw toApiException(err);
    }
  }

  /// 删除托管的密码。
  Future<void> deleteSecret(String resourceId) async {
    try {
      await _dio.delete<void>('/api/resources/$resourceId/secret');
    } on DioException catch (err) {
      throw toApiException(err);
    }
  }

  /// GET 请求，返回解析后的 JSON。
  Future<dynamic> get(String path, {Map<String, dynamic>? query, Map<String, String>? headers}) async {
    try {
      final Response<dynamic> response = await _dio.get<dynamic>(
        path,
        queryParameters: query,
        options: headers == null ? null : Options(headers: headers),
      );
      return response.data;
    } on DioException catch (err) {
      throw toApiException(err);
    }
  }

  // ---------------------------------------------------------------- 认证

  /// 为连接探测、登录等强交互请求加硬超时兜底，避免 DNS 解析或握手卡死导致转圈过久。
  Future<T> _withHardTimeout<T>(
    Duration limit,
    Future<T> Function(CancelToken cancelToken) action,
  ) async {
    final CancelToken cancelToken = CancelToken();
    try {
      return await action(cancelToken).timeout(limit);
    } on TimeoutException {
      if (!cancelToken.isCancelled) cancelToken.cancel('hard_timeout');
      throw ApiException('连接超时，请检查服务端地址与网络', isNetworkError: true);
    }
  }

  /// 登录并保存登录态，返回用户信息。
  ///
  /// 服务端渐进延迟最高 15s，因此超时必须大于该上限，避免正确密码在延迟期间被客户端提前取消。
  Future<User> login(String username, String password) async {
    try {
      final Response<dynamic> response = await _withHardTimeout(
        const Duration(seconds: 25),
        (CancelToken token) => _dio.post<dynamic>(
          '/api/auth/login',
          data: <String, dynamic>{'username': username, 'password': password},
          cancelToken: token,
          options: Options(
            sendTimeout: const Duration(seconds: 5),
            receiveTimeout: const Duration(seconds: 20),
          ),
        ),
      );
      final AuthTokens tokens = AuthTokens.fromJson(response.data as Map<String, dynamic>);
      final User? user = tokens.user;
      if (user == null) throw ApiException('登录响应缺少用户信息');
      await _prefs.saveSession(tokens);
      // 密码只留在内存，供密码托管派生密钥；不写入本地存储。
      _prefs.sessionPassword = password;
      return user;
    } on DioException catch (err) {
      throw toApiException(err);
    }
  }

  /// 退出登录：撤销服务端令牌并清空本地登录态。
  Future<void> logout() async {
    final String? refreshToken = _prefs.refreshToken;
    try {
      if (refreshToken != null && refreshToken.isNotEmpty) {
        await _dio.post<dynamic>(
          '/api/auth/logout',
          data: <String, dynamic>{'refresh_token': refreshToken},
        );
      }
    } on DioException {
      // 服务端不可达也要清本地状态。
    } finally {
      await _prefs.clearSession();
    }
  }

  /// 当前登录用户（使用短超时快速失败，避免断联时启动/校验长时间转圈）。
  Future<User> me() async {
    try {
      final Response<dynamic> response = await _withHardTimeout(
        const Duration(seconds: 2),
        (CancelToken token) => _dio.get<dynamic>(
          '/api/auth/me',
          cancelToken: token,
          options: Options(
            sendTimeout: const Duration(milliseconds: 1500),
            receiveTimeout: const Duration(seconds: 2),
          ),
        ),
      );
      return User.fromJson(response.data as Map<String, dynamic>);
    } on DioException catch (err) {
      throw toApiException(err);
    }
  }

  /// 修改登录密码。
  Future<void> changePassword(String oldPassword, String newPassword) async {
    try {
      await _dio.patch<dynamic>(
        '/api/auth/password',
        data: <String, dynamic>{'old_password': oldPassword, 'new_password': newPassword},
      );
    } on DioException catch (err) {
      throw toApiException(err);
    }
  }

  /// 健康检查，用于设置页「测试连接」。
  Future<ServerHealth> health() async {
    try {
      final Response<dynamic> response = await _withHardTimeout(
        const Duration(seconds: 2),
        (CancelToken token) => _dio.get<dynamic>(
          '/api/health',
          cancelToken: token,
          options: Options(
            sendTimeout: const Duration(milliseconds: 1500),
            receiveTimeout: const Duration(seconds: 2),
          ),
        ),
      );
      return ServerHealth.fromJson(response.data as Map<String, dynamic>);
    } on DioException catch (err) {
      throw toApiException(err);
    }
  }

  // ---------------------------------------------------------------- 内部

  /// 注入令牌并在 401 时续期重试。
  Interceptor _authInterceptor() {
    return InterceptorsWrapper(
      onRequest: (RequestOptions options, RequestInterceptorHandler handler) {
        final String? token = _prefs.accessToken;
        if (token != null && token.isNotEmpty) {
          options.headers['Authorization'] = 'Bearer $token';
        }
        handler.next(options);
      },
      onError: (DioException err, ErrorInterceptorHandler handler) async {
        if (err.response?.statusCode != 401) {
          handler.next(err);
          return;
        }

        final String path = err.requestOptions.path;
        if (path.startsWith('/api/auth/login') || path.startsWith('/api/auth/refresh')) {
          // 登录与续期本身返回 401 时不重试，交给调用方处理。
          handler.next(err);
          return;
        }

        final bool refreshed = await _refreshAccessToken();
        if (!refreshed) {
          handler.reject(
            DioException(
              requestOptions: err.requestOptions,
              response: err.response,
              type: DioExceptionType.badResponse,
              error: AuthExpiredException(),
            ),
          );
          return;
        }

        // 流式请求（上传）无法安全重放，交回调用方重新发起。
        if (err.requestOptions.data is Stream || err.requestOptions.data is FormData) {
          handler.reject(err);
          return;
        }

        try {
          handler.resolve(await _retry(err.requestOptions));
        } on DioException catch (retryError) {
          handler.next(retryError);
        }
      },
    );
  }

  /// 用 refresh token 换新令牌，并发调用只执行一次。
  Future<bool> _refreshAccessToken() {
    final Future<bool>? running = _refreshing;
    if (running != null) return running;

    final Future<bool> future = _doRefresh();
    _refreshing = future;
    return future.whenComplete(() {
      _refreshing = null;
    });
  }

  Future<bool> _doRefresh() async {
    final String? refreshToken = _prefs.refreshToken;
    if (refreshToken == null || refreshToken.isEmpty) return false;

    try {
      final Response<dynamic> response = await _withHardTimeout(
        const Duration(seconds: 2),
        (CancelToken token) => _refreshDio.post<dynamic>(
          '/api/auth/refresh',
          data: <String, dynamic>{'refresh_token': refreshToken},
          cancelToken: token,
        ),
      );
      final AuthTokens tokens = AuthTokens.fromJson(response.data as Map<String, dynamic>);
      await _prefs.saveSession(tokens);
      return true;
    } on ApiException {
      return false;
    } on DioException catch (err) {
      final int? status = err.response?.statusCode;
      // 仅在服务端明确拒绝续期时清空登录态，网络断联或超时应保留本地会话。
      if (status == 401 || status == 403) {
        await _prefs.clearSession();
      }
      return false;
    }
  }

  Future<Response<dynamic>> _retry(RequestOptions options) {
    return _dio.request<dynamic>(
      options.path,
      data: options.data,
      queryParameters: options.queryParameters,
      options: Options(
        method: options.method,
        headers: Map<String, dynamic>.from(options.headers),
        responseType: options.responseType,
        contentType: options.contentType,
        followRedirects: options.followRedirects,
        validateStatus: options.validateStatus,
        receiveDataWhenStatusError: options.receiveDataWhenStatusError,
      ),
    );
  }

  /// 把 dio 异常转换为带服务端文案的 [ApiException]。
  static ApiException toApiException(DioException err) {
    final Object? cause = err.error;
    if (cause is ApiException) return cause;

    final Response<dynamic>? response = err.response;
    if (response != null) {
      final Object? data = response.data;
      String message = '请求失败（${response.statusCode}）';
      Map<String, dynamic>? payload;
      if (data is Map<String, dynamic>) {
        payload = data;
        final Object? errorText = data['error'];
        if (errorText is String && errorText.isNotEmpty) message = errorText;
      }
      return ApiException(message, statusCode: response.statusCode, payload: payload);
    }

    if (err.type == DioExceptionType.connectionTimeout ||
        err.type == DioExceptionType.receiveTimeout ||
        err.type == DioExceptionType.sendTimeout) {
      return ApiException('请求超时，请检查网络与服务端状态', isNetworkError: true);
    }
    if (err.type == DioExceptionType.connectionError) {
      return ApiException('无法连接服务端，请检查地址与网络', isNetworkError: true);
    }
    if (err.type == DioExceptionType.unknown) {
      final String detail = '${cause ?? ''} ${err.message ?? ''}'.toLowerCase();
      final bool isSocketLike = detail.contains('socketexception') ||
          detail.contains('connection refused') ||
          detail.contains('connection reset') ||
          detail.contains('network is unreachable') ||
          detail.contains('failed host lookup');
      final bool isTls = detail.contains('handshakeexception') ||
          detail.contains('certificate');
      if (isTls) {
        return ApiException('安全连接失败，请检查 HTTPS 证书配置');
      }
      if (isSocketLike) {
        return ApiException('无法连接服务端，请检查地址与网络', isNetworkError: true);
      }
      return ApiException('请求失败，请稍后重试');
    }
    return ApiException('网络错误，请稍后重试');
  }
}
