import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core/theme.dart';
import '../services/api_service.dart';
import '../services/auth_providers.dart';
import '../services/providers.dart';

/// 强制改密页（决策 24）。
///
/// 待改密账号只能停留在这一页：服务端对业务接口一律返回 403。改密成功后
/// 服务端清除标记，但已签发的 access token 仍带标记，故退出登录重新进入。
class ChangePasswordPage extends ConsumerStatefulWidget {
  const ChangePasswordPage({super.key});

  @override
  ConsumerState<ChangePasswordPage> createState() => _ChangePasswordPageState();
}

class _ChangePasswordPageState extends ConsumerState<ChangePasswordPage> {
  final TextEditingController _oldController = TextEditingController();
  final TextEditingController _newController = TextEditingController();
  final TextEditingController _confirmController = TextEditingController();

  final FocusNode _oldFocus = FocusNode();
  final FocusNode _newFocus = FocusNode();
  final FocusNode _confirmFocus = FocusNode();

  bool _obscureOld = true;
  bool _obscureNew = true;
  bool _obscureConfirm = true;

  String? _error;
  bool _submitting = false;

  @override
  void dispose() {
    _oldFocus.dispose();
    _newFocus.dispose();
    _confirmFocus.dispose();
    _oldController.dispose();
    _newController.dispose();
    _confirmController.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    final String oldPassword = _oldController.text;
    final String newPassword = _newController.text;
    final String confirm = _confirmController.text;

    if (oldPassword.isEmpty || newPassword.isEmpty) {
      setState(() => _error = '请填写当前密码与新密码');
      return;
    }
    if (newPassword != confirm) {
      setState(() => _error = '两次输入的新密码不一致');
      return;
    }
    if (newPassword == oldPassword) {
      setState(() => _error = '新密码不能与当前密码相同');
      return;
    }

    setState(() {
      _submitting = true;
      _error = null;
    });

    final ApiService api = ref.read(apiServiceProvider);
    try {
      await api.changePassword(oldPassword, newPassword);
      if (!mounted) return;
      // 重新登录才能拿到不带标记的 token。
      await ref.read(authProvider.notifier).signOut();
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

    return Scaffold(
      body: Stack(
        children: <Widget>[
          Positioned.fill(
            child: DecoratedBox(
              decoration: BoxDecoration(
                gradient: RadialGradient(
                  center: const Alignment(0, -0.75),
                  radius: 1.15,
                  colors: isDark
                      ? const <Color>[Color(0xFF132238), Color(0xFF000000)]
                      : const <Color>[Color(0xFFE6F0FF), Color(0xFFF2F2F7)],
                ),
              ),
            ),
          ),
          SafeArea(
            child: Center(
              child: SingleChildScrollView(
                padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 32),
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 420),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: <Widget>[
                      Center(
                        child: Container(
                          width: 64,
                          height: 64,
                          decoration: BoxDecoration(
                            color: scheme.primary.withValues(alpha: 0.14),
                            borderRadius: BorderRadius.circular(18),
                          ),
                          child: Icon(Icons.lock_reset_rounded, size: 32, color: scheme.primary),
                        ),
                      ),
                      const SizedBox(height: 16),
                      Text(
                        '修改密码',
                        textAlign: TextAlign.center,
                        style: theme.textTheme.headlineSmall?.copyWith(fontSize: 26),
                      ),
                      const SizedBox(height: 6),
                      Text(
                        '首次登录或密码被重置后需先修改密码',
                        textAlign: TextAlign.center,
                        style: TextStyle(color: scheme.onSurfaceVariant, fontSize: 14),
                      ),
                      const SizedBox(height: 26),
                      Container(
                        padding: const EdgeInsets.all(22),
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
                              controller: _oldController,
                              focusNode: _oldFocus,
                              decoration: InputDecoration(
                                labelText: '当前密码',
                                prefixIcon: const Icon(Icons.lock_outline_rounded, size: 19),
                                suffixIcon: IconButton(
                                  tooltip: _obscureOld ? '显示密码' : '隐藏密码',
                                  icon: Icon(
                                    _obscureOld ? Icons.visibility_outlined : Icons.visibility_off_outlined,
                                    size: 19,
                                  ),
                                  onPressed: () => setState(() => _obscureOld = !_obscureOld),
                                ),
                              ),
                              obscureText: _obscureOld,
                              textInputAction: TextInputAction.next,
                              onSubmitted: (_) => _newFocus.requestFocus(),
                              readOnly: _submitting,
                            ),
                            const SizedBox(height: 12),
                            TextField(
                              controller: _newController,
                              focusNode: _newFocus,
                              decoration: InputDecoration(
                                labelText: '新密码',
                                prefixIcon: const Icon(Icons.key_rounded, size: 19),
                                suffixIcon: IconButton(
                                  tooltip: _obscureNew ? '显示密码' : '隐藏密码',
                                  icon: Icon(
                                    _obscureNew ? Icons.visibility_outlined : Icons.visibility_off_outlined,
                                    size: 19,
                                  ),
                                  onPressed: () => setState(() => _obscureNew = !_obscureNew),
                                ),
                              ),
                              obscureText: _obscureNew,
                              textInputAction: TextInputAction.next,
                              onSubmitted: (_) => _confirmFocus.requestFocus(),
                              readOnly: _submitting,
                            ),
                            const SizedBox(height: 12),
                            TextField(
                              controller: _confirmController,
                              focusNode: _confirmFocus,
                              decoration: InputDecoration(
                                labelText: '确认新密码',
                                prefixIcon: const Icon(Icons.check_circle_outline_rounded, size: 19),
                                suffixIcon: IconButton(
                                  tooltip: _obscureConfirm ? '显示密码' : '隐藏密码',
                                  icon: Icon(
                                    _obscureConfirm ? Icons.visibility_outlined : Icons.visibility_off_outlined,
                                    size: 19,
                                  ),
                                  onPressed: () => setState(() => _obscureConfirm = !_obscureConfirm),
                                ),
                              ),
                              obscureText: _obscureConfirm,
                              textInputAction: TextInputAction.done,
                              onSubmitted: (_) => _submit(),
                              readOnly: _submitting,
                            ),
                            if (_error != null) ...<Widget>[
                              const SizedBox(height: 12),
                              Container(
                                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
                                decoration: BoxDecoration(
                                  color: scheme.error.withValues(alpha: 0.1),
                                  borderRadius: BorderRadius.circular(10),
                                ),
                                child: Text(
                                  _error!,
                                  style: TextStyle(fontSize: 13, color: scheme.error, fontWeight: FontWeight.w500),
                                ),
                              ),
                            ],
                            const SizedBox(height: 18),
                            FilledButton(
                              onPressed: _submitting ? null : _submit,
                              child: Text(_submitting ? '提交中…' : '修改并重新登录'),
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
        ],
      ),
    );
  }
}
