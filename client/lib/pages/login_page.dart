import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../models/resource.dart';
import '../services/api_service.dart';
import '../services/auth_providers.dart';
import '../services/providers.dart';

/// 登录页：服务端地址、用户名与密码（决策 61）。
///
/// 首次使用时地址必填，默认值来自 [kDefaultServerUrl]；地址会在登录前写入本地，
/// 接口客户端随即切换 base URL。
class LoginPage extends ConsumerStatefulWidget {
  const LoginPage({super.key});

  @override
  ConsumerState<LoginPage> createState() => _LoginPageState();
}

class _LoginPageState extends ConsumerState<LoginPage> {
  late final TextEditingController _serverController;
  final TextEditingController _usernameController = TextEditingController();
  final TextEditingController _passwordController = TextEditingController();

  String? _error;
  bool _submitting = false;
  bool _testing = false;
  String? _testResult;

  @override
  void initState() {
    super.initState();
    _serverController = TextEditingController(text: ref.read(prefsProvider).serverUrl);
  }

  @override
  void dispose() {
    _serverController.dispose();
    _usernameController.dispose();
    _passwordController.dispose();
    super.dispose();
  }

  /// 校验并规范化服务端地址，非法时返回 null。
  String? _normalizedServerUrl() {
    final String raw = _serverController.text.trim();
    if (raw.isEmpty) return null;
    final Uri? uri = Uri.tryParse(raw);
    if (uri == null || !uri.hasScheme || (uri.scheme != 'http' && uri.scheme != 'https')) {
      return null;
    }
    return ApiService.normalizeBaseUrl(raw);
  }

  Future<void> _testConnection() async {
    final String? url = _normalizedServerUrl();
    if (url == null) {
      setState(() => _testResult = '请填写以 http:// 或 https:// 开头的地址');
      return;
    }

    setState(() {
      _testing = true;
      _testResult = null;
    });
    final ApiService api = ref.read(apiServiceProvider);
    api.updateServerUrl(url);
    try {
      final ServerHealth health = await api.health();
      setState(() => _testResult = '连接成功：服务端 ${health.version}，资源 ${health.resourceCount} 个');
    } on ApiException catch (err) {
      setState(() => _testResult = err.message);
    } finally {
      setState(() => _testing = false);
    }
  }

  Future<void> _submit() async {
    final String? url = _normalizedServerUrl();
    if (url == null) {
      setState(() => _error = '请填写以 http:// 或 https:// 开头的服务端地址');
      return;
    }
    final String username = _usernameController.text.trim();
    final String password = _passwordController.text;
    if (username.isEmpty || password.isEmpty) {
      setState(() => _error = '请输入用户名与密码');
      return;
    }

    setState(() {
      _submitting = true;
      _error = null;
    });

    final ApiService api = ref.read(apiServiceProvider);
    try {
      await ref.read(prefsProvider).setServerUrl(url);
      api.updateServerUrl(url);
      final User user = await api.login(username, password);
      if (!mounted) return;
      ref.read(authProvider.notifier).signedIn(user);
    } on ApiException catch (err) {
      if (!mounted) return;
      setState(() => _error = err.message);
    } finally {
      if (mounted) setState(() => _submitting = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final ColorScheme scheme = Theme.of(context).colorScheme;

    return Scaffold(
      body: Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(24),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 420),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: <Widget>[
                Icon(Icons.inventory_2_outlined, size: 56, color: scheme.primary),
                const SizedBox(height: 12),
                Text(
                  'NutVault',
                  textAlign: TextAlign.center,
                  style: Theme.of(context).textTheme.headlineSmall?.copyWith(fontWeight: FontWeight.w600),
                ),
                const SizedBox(height: 4),
                Text(
                  '连接你的素材库',
                  textAlign: TextAlign.center,
                  style: TextStyle(color: scheme.onSurfaceVariant),
                ),
                const SizedBox(height: 24),
                TextField(
                  controller: _serverController,
                  keyboardType: TextInputType.url,
                  decoration: const InputDecoration(
                    labelText: '服务端地址',
                    hintText: 'http://192.168.1.10:8080',
                  ),
                  enabled: !_submitting,
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: _usernameController,
                  decoration: const InputDecoration(labelText: '用户名'),
                  autocorrect: false,
                  enabled: !_submitting,
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: _passwordController,
                  decoration: const InputDecoration(labelText: '密码'),
                  obscureText: true,
                  onSubmitted: (_) => _submit(),
                  enabled: !_submitting,
                ),
                const SizedBox(height: 12),
                Row(
                  children: <Widget>[
                    TextButton.icon(
                      onPressed: _testing ? null : _testConnection,
                      icon: const Icon(Icons.wifi_tethering, size: 18),
                      label: Text(_testing ? '测试中…' : '测试连接'),
                    ),
                    const Spacer(),
                    if (_testResult != null)
                      Flexible(
                        child: Text(
                          _testResult!,
                          textAlign: TextAlign.right,
                          style: TextStyle(
                            fontSize: 12,
                            color: _testResult!.startsWith('连接成功') ? scheme.primary : scheme.error,
                          ),
                        ),
                      ),
                  ],
                ),
                if (_error != null) ...<Widget>[
                  const SizedBox(height: 8),
                  Text(_error!, style: TextStyle(color: scheme.error)),
                ],
                const SizedBox(height: 16),
                FilledButton(
                  onPressed: _submitting ? null : _submit,
                  child: Text(_submitting ? '登录中…' : '登录'),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
