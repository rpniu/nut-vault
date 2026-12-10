import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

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

  String? _error;
  bool _submitting = false;

  @override
  void dispose() {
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
                Icon(Icons.lock_reset_outlined, size: 56, color: scheme.primary),
                const SizedBox(height: 12),
                Text(
                  '修改密码',
                  textAlign: TextAlign.center,
                  style: Theme.of(context).textTheme.headlineSmall?.copyWith(fontWeight: FontWeight.w600),
                ),
                const SizedBox(height: 4),
                Text(
                  '首次登录或密码被重置后需先修改密码',
                  textAlign: TextAlign.center,
                  style: TextStyle(color: scheme.onSurfaceVariant),
                ),
                const SizedBox(height: 24),
                TextField(
                  controller: _oldController,
                  decoration: const InputDecoration(labelText: '当前密码'),
                  obscureText: true,
                  enabled: !_submitting,
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: _newController,
                  decoration: const InputDecoration(labelText: '新密码'),
                  obscureText: true,
                  enabled: !_submitting,
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: _confirmController,
                  decoration: const InputDecoration(labelText: '确认新密码'),
                  obscureText: true,
                  onSubmitted: (_) => _submit(),
                  enabled: !_submitting,
                ),
                if (_error != null) ...<Widget>[
                  const SizedBox(height: 8),
                  Text(_error!, style: TextStyle(color: scheme.error)),
                ],
                const SizedBox(height: 16),
                FilledButton(
                  onPressed: _submitting ? null : _submit,
                  child: Text(_submitting ? '提交中…' : '修改并重新登录'),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
