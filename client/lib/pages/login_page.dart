import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core/theme.dart';
import '../models/resource.dart';
import '../services/api_service.dart';
import '../services/app_lifecycle.dart';
import '../services/auth_providers.dart';
import '../services/providers.dart';
import '../widgets/glass_surface.dart';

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

  // 独立且生命周期稳定的 FocusNode，避免快速交替点击输入框时软键盘抢焦点失效。
  final FocusNode _serverFocus = FocusNode();
  final FocusNode _usernameFocus = FocusNode();
  final FocusNode _passwordFocus = FocusNode();

  String? _error;
  bool _submitting = false;
  bool _testing = false;
  bool _obscurePassword = true;

  // 连接测试结果浮窗状态与自动消失定时器。
  String? _toastMessage;
  bool _toastSuccess = false;
  Timer? _toastTimer;

  // 双击返回退出计时。
  DateTime? _lastBackAt;

  // 快速切换输入框后合并延迟唤起软键盘，避免 Android IME hide/show 竞态导致键盘不弹出。
  Timer? _imeShowTimer;

  @override
  void initState() {
    super.initState();
    _serverController = TextEditingController(text: ref.read(prefsProvider).serverUrl);
  }

  @override
  void dispose() {
    _toastTimer?.cancel();
    _imeShowTimer?.cancel();
    _serverFocus.dispose();
    _usernameFocus.dispose();
    _passwordFocus.dispose();
    _serverController.dispose();
    _usernameController.dispose();
    _passwordController.dispose();
    super.dispose();
  }

  void _scheduleShowKeyboard(FocusNode node) {
    if (_submitting) return;
    _imeShowTimer?.cancel();
    _imeShowTimer = Timer(const Duration(milliseconds: 80), () {
      if (!mounted || _submitting || !node.hasFocus) return;
      SystemChannels.textInput.invokeMethod<void>('TextInput.show');
    });
  }

  void _showToast(String message, {required bool success}) {
    _toastTimer?.cancel();
    setState(() {
      _toastMessage = message;
      _toastSuccess = success;
    });
    _toastTimer = Timer(const Duration(milliseconds: 2600), () {
      if (!mounted) return;
      setState(() => _toastMessage = null);
    });
  }

  void _handleBack() {
    final DateTime now = DateTime.now();
    if (_lastBackAt == null || now.difference(_lastBackAt!) > const Duration(seconds: 2)) {
      _lastBackAt = now;
      _showToast('再按一次返回退出应用', success: true);
      return;
    }
    unawaited(exitToBackground());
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
      _showToast('请填写以 http:// 或 https:// 开头的地址', success: false);
      return;
    }

    setState(() => _testing = true);
    final ApiService api = ref.read(apiServiceProvider);
    api.updateServerUrl(url);
    try {
      final ServerHealth health = await api.health();
      if (!mounted) return;
      _showToast('连接成功：资源 ${health.resourceCount} 个', success: true);
    } on ApiException catch (err) {
      if (!mounted) return;
      _showToast(err.message, success: false);
    } finally {
      if (mounted) setState(() => _testing = false);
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

    FocusScope.of(context).unfocus();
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
    final ThemeData theme = Theme.of(context);
    final ColorScheme scheme = theme.colorScheme;
    final VaultColors vault = context.vaultColors;
    final bool isDark = theme.brightness == Brightness.dark;
    final double topSafe = MediaQuery.paddingOf(context).top;

    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (bool didPop, Object? result) {
        if (didPop) return;
        _handleBack();
      },
      child: Scaffold(
        resizeToAvoidBottomInset: true,
        body: Stack(
          children: <Widget>[
            // 柔和的环境光背景，为登录卡片提供克制的纵深感。
            Positioned.fill(
              child: DecoratedBox(
                decoration: BoxDecoration(
                  gradient: RadialGradient(
                    center: const Alignment(0, -0.75),
                    radius: 1.15,
                    colors: isDark
                        ? <Color>[
                            const Color(0xFF132238),
                            const Color(0xFF000000),
                          ]
                        : <Color>[
                            const Color(0xFFE6F0FF),
                            const Color(0xFFF2F2F7),
                          ],
                  ),
                ),
              ),
            ),
            SafeArea(
              child: Align(
                alignment: Alignment.topCenter,
                child: SingleChildScrollView(
                  padding: const EdgeInsets.fromLTRB(20, 22, 20, 24),
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 420),
                    child: AutofillGroup(
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: <Widget>[
                          // 横向紧凑排列图标与标语，整体上移，避免 Android 软键盘遮挡表单与登录按钮。
                          Row(
                            mainAxisAlignment: MainAxisAlignment.center,
                            children: <Widget>[
                              Container(
                                width: 44,
                                height: 44,
                                decoration: BoxDecoration(
                                  gradient: LinearGradient(
                                    begin: Alignment.topLeft,
                                    end: Alignment.bottomRight,
                                    colors: isDark
                                        ? const <Color>[Color(0xFF3DA2FF), Color(0xFF0A6AD8)]
                                        : const <Color>[Color(0xFF2B8BFF), Color(0xFF005EC9)],
                                  ),
                                  borderRadius: BorderRadius.circular(13),
                                  boxShadow: <BoxShadow>[
                                    BoxShadow(
                                      color: scheme.primary.withValues(alpha: isDark ? 0.35 : 0.25),
                                      blurRadius: 14,
                                      offset: const Offset(0, 5),
                                    ),
                                  ],
                                ),
                                child: const Icon(Icons.inventory_2_rounded, size: 22, color: Colors.white),
                              ),
                              const SizedBox(width: 12),
                              Column(
                                mainAxisSize: MainAxisSize.min,
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: <Widget>[
                                  Text(
                                    'NutVault',
                                    style: theme.textTheme.headlineMedium?.copyWith(fontSize: 22),
                                  ),
                                  const SizedBox(height: 1),
                                  Text(
                                    '连接你的素材库',
                                    style: theme.textTheme.bodyMedium?.copyWith(
                                      color: scheme.onSurfaceVariant,
                                      fontSize: 13,
                                    ),
                                  ),
                                ],
                              ),
                            ],
                          ),
                          const SizedBox(height: 16),
                          Container(
                            padding: const EdgeInsets.fromLTRB(20, 18, 20, 14),
                            decoration: BoxDecoration(
                              color: scheme.surfaceContainerLowest,
                              borderRadius: BorderRadius.circular(22),
                              border: Border.all(color: scheme.outlineVariant, width: 0.8),
                              boxShadow: <BoxShadow>[
                                BoxShadow(
                                  color: vault.subtleCardShadow,
                                  blurRadius: 32,
                                  offset: const Offset(0, 12),
                                ),
                              ],
                            ),
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: <Widget>[
                                TextField(
                                  controller: _serverController,
                                  focusNode: _serverFocus,
                                  keyboardType: TextInputType.url,
                                  textInputAction: TextInputAction.next,
                                  onTap: () => _scheduleShowKeyboard(_serverFocus),
                                  onSubmitted: (_) => _usernameFocus.requestFocus(),
                                  readOnly: _submitting,
                                  decoration: const InputDecoration(
                                    labelText: '服务端地址',
                                    hintText: 'http://192.168.1.10:8080',
                                    prefixIcon: Icon(Icons.dns_outlined, size: 19),
                                  ),
                                ),
                                const SizedBox(height: 10),
                                TextField(
                                  controller: _usernameController,
                                  focusNode: _usernameFocus,
                                  autofillHints: const <String>[AutofillHints.username],
                                  autocorrect: false,
                                  textInputAction: TextInputAction.next,
                                  onTap: () => _scheduleShowKeyboard(_usernameFocus),
                                  onSubmitted: (_) => _passwordFocus.requestFocus(),
                                  readOnly: _submitting,
                                  decoration: const InputDecoration(
                                    labelText: '用户名',
                                    prefixIcon: Icon(Icons.person_outline_rounded, size: 19),
                                  ),
                                ),
                                const SizedBox(height: 10),
                                TextField(
                                  controller: _passwordController,
                                  focusNode: _passwordFocus,
                                  autofillHints: const <String>[AutofillHints.password],
                                  obscureText: _obscurePassword,
                                  textInputAction: TextInputAction.done,
                                  onTap: () => _scheduleShowKeyboard(_passwordFocus),
                                  onSubmitted: (_) => _submit(),
                                  readOnly: _submitting,
                                  decoration: InputDecoration(
                                    labelText: '密码',
                                    prefixIcon: const Icon(Icons.lock_outline_rounded, size: 19),
                                    suffixIcon: IconButton(
                                      tooltip: _obscurePassword ? '显示密码' : '隐藏密码',
                                      icon: Icon(
                                        _obscurePassword
                                            ? Icons.visibility_outlined
                                            : Icons.visibility_off_outlined,
                                        size: 19,
                                      ),
                                      onPressed: () {
                                        setState(() => _obscurePassword = !_obscurePassword);
                                      },
                                    ),
                                  ),
                                ),
                                if (_error != null) ...<Widget>[
                                  const SizedBox(height: 10),
                                  Container(
                                    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                                    decoration: BoxDecoration(
                                      color: scheme.error.withValues(alpha: 0.1),
                                      borderRadius: BorderRadius.circular(10),
                                    ),
                                    child: Row(
                                      children: <Widget>[
                                        Icon(Icons.error_outline_rounded, size: 16, color: scheme.error),
                                        const SizedBox(width: 8),
                                        Expanded(
                                          child: Text(
                                            _error!,
                                            style: TextStyle(
                                              fontSize: 13,
                                              color: scheme.error,
                                              fontWeight: FontWeight.w500,
                                            ),
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                ],
                                // 登录按钮紧跟密码框，避免软键盘弹起时被遮挡。
                                const SizedBox(height: 14),
                                FilledButton(
                                  onPressed: _submitting ? null : _submit,
                                  child: _submitting
                                      ? const SizedBox(
                                          width: 18,
                                          height: 18,
                                          child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white),
                                        )
                                      : const Text('登录'),
                                ),
                                const SizedBox(height: 6),
                                Row(
                                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                                  children: <Widget>[
                                    TextButton.icon(
                                      style: TextButton.styleFrom(
                                        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                                        minimumSize: const Size(0, 34),
                                      ),
                                      onPressed: _testing ? null : _testConnection,
                                      icon: _testing
                                          ? const SizedBox(
                                              width: 14,
                                              height: 14,
                                              child: CircularProgressIndicator(strokeWidth: 2),
                                            )
                                          : const Icon(Icons.wifi_tethering_rounded, size: 16),
                                      label: Text(_testing ? '测试中…' : '测试连接'),
                                    ),
                                    TextButton(
                                      style: TextButton.styleFrom(
                                        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                                        minimumSize: const Size(0, 34),
                                      ),
                                      onPressed: _submitting
                                          ? null
                                          : () => ref.read(authProvider.notifier).continueAsGuest(),
                                      child: const Text('跳过登录'),
                                    ),
                                  ],
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
            // 顶部定时消失的浮窗提示（连接成功/失败或双击返回退出提示）。
            if (_toastMessage != null)
              Positioned(
                top: topSafe + 12,
                left: 20,
                right: 20,
                child: IgnorePointer(
                  child: Center(
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 420),
                      child: Material(
                        color: Colors.transparent,
                        child: GlassSurface(
                          borderRadius: BorderRadius.circular(14),
                          border: Border.all(
                            color: (_toastSuccess ? vault.success : scheme.error).withValues(alpha: 0.45),
                            width: 0.9,
                          ),
                          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: <Widget>[
                              Icon(
                                _toastSuccess ? Icons.check_circle_rounded : Icons.error_rounded,
                                size: 17,
                                color: _toastSuccess ? vault.success : scheme.error,
                              ),
                              const SizedBox(width: 8),
                              Flexible(
                                child: Text(
                                  _toastMessage!,
                                  style: TextStyle(
                                    fontSize: 13,
                                    fontWeight: FontWeight.w500,
                                    color: _toastSuccess ? vault.success : scheme.error,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}
