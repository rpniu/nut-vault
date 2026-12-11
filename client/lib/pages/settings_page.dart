import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../models/resource.dart';
import '../services/api_service.dart';
import '../services/auth_providers.dart';
import '../services/providers.dart';

/// 设置页：服务端地址、主题与退出登录（决策 58、61）。
class SettingsPage extends ConsumerStatefulWidget {
  const SettingsPage({super.key});

  @override
  ConsumerState<SettingsPage> createState() => _SettingsPageState();
}

class _SettingsPageState extends ConsumerState<SettingsPage> {
  late final TextEditingController _serverController;
  String? _message;
  bool _testing = false;
  ServerHealth? _health;

  @override
  void initState() {
    super.initState();
    _serverController = TextEditingController(text: ref.read(prefsProvider).serverUrl);
    Future.microtask(_loadHealth);
  }

  @override
  void dispose() {
    _serverController.dispose();
    super.dispose();
  }

  Future<void> _loadHealth() async {
    try {
      final ServerHealth health = await ref.read(apiServiceProvider).health();
      if (mounted) setState(() => _health = health);
    } on ApiException {
      // 连接失败不打扰用户，测试连接按钮会给出原因。
    }
  }

  Future<void> _saveServerUrl() async {
    final String raw = _serverController.text.trim();
    final Uri? uri = Uri.tryParse(raw);
    if (uri == null || !uri.hasScheme || (uri.scheme != 'http' && uri.scheme != 'https')) {
      setState(() => _message = '请填写以 http:// 或 https:// 开头的地址');
      return;
    }

    final String url = ApiService.normalizeBaseUrl(raw);
    final bool changed = url != ApiService.normalizeBaseUrl(ref.read(prefsProvider).serverUrl);
    if (changed) {
      // 地址换了就不再沿用旧登录态：保存后立刻发出的请求会把旧令牌发到新主机。
      // 先对旧地址发登出，再切换地址。
      await ref.read(authProvider.notifier).signOut();
    }
    await ref.read(prefsProvider).setServerUrl(url);
    ref.read(apiServiceProvider).updateServerUrl(url);
    if (!mounted) return;

    setState(() {
      _message = changed ? '地址已保存，请重新登录' : '地址已保存';
      _serverController.text = url;
    });
    await _loadHealth();
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('服务端地址已保存')));
  }

  Future<void> _testConnection() async {
    setState(() {
      _testing = true;
      _message = null;
    });
    try {
      final ServerHealth health = await ref.read(apiServiceProvider).health();
      if (!mounted) return;
      setState(() {
        _health = health;
        _message = '连接成功：服务端 ${health.version}';
      });
    } on ApiException catch (err) {
      if (!mounted) return;
      setState(() => _message = err.message);
    } finally {
      if (mounted) setState(() => _testing = false);
    }
  }

  Future<void> _signOut() async {
    final bool? confirmed = await showDialog<bool>(
      context: context,
      builder: (BuildContext context) => AlertDialog(
        title: const Text('退出登录'),
        content: const Text('退出后需要重新输入账号密码。'),
        actions: <Widget>[
          TextButton(onPressed: () => Navigator.of(context).pop(false), child: const Text('取消')),
          FilledButton(onPressed: () => Navigator.of(context).pop(true), child: const Text('退出')),
        ],
      ),
    );
    if (confirmed != true) return;

    await ref.read(authProvider.notifier).signOut();
    if (!mounted) return;
    Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context) {
    final ColorScheme scheme = Theme.of(context).colorScheme;
    final ThemeMode mode = ref.watch(themeModeProvider);

    return Scaffold(
      appBar: AppBar(title: const Text('设置')),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: <Widget>[
          Card(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Text('服务端', style: Theme.of(context).textTheme.titleMedium),
                  const SizedBox(height: 12),
                  TextField(
                    controller: _serverController,
                    keyboardType: TextInputType.url,
                    decoration: const InputDecoration(labelText: '地址'),
                  ),
                  const SizedBox(height: 12),
                  Row(
                    children: <Widget>[
                      FilledButton(onPressed: _saveServerUrl, child: const Text('保存')),
                      const SizedBox(width: 8),
                      OutlinedButton(
                        onPressed: _testing ? null : _testConnection,
                        child: Text(_testing ? '测试中…' : '测试连接'),
                      ),
                    ],
                  ),
                  if (_message != null) ...<Widget>[
                    const SizedBox(height: 8),
                    Text(
                      _message!,
                      style: TextStyle(
                        color: _message!.startsWith('连接成功') || _message == '地址已保存'
                            ? scheme.primary
                            : scheme.error,
                      ),
                    ),
                  ],
                  if (_health != null) ...<Widget>[
                    const SizedBox(height: 8),
                    Text(
                      '服务端 ${_health!.version} · 资源 ${_health!.resourceCount} 个 · '
                      '待审核 ${_health!.pendingCount} 个',
                      style: TextStyle(color: scheme.onSurfaceVariant, fontSize: 12),
                    ),
                  ],
                ],
              ),
            ),
          ),
          const SizedBox(height: 12),
          Card(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Text('主题', style: Theme.of(context).textTheme.titleMedium),
                  const SizedBox(height: 12),
                  SegmentedButton<ThemeMode>(
                    segments: const <ButtonSegment<ThemeMode>>[
                      ButtonSegment<ThemeMode>(value: ThemeMode.system, label: Text('跟随系统')),
                      ButtonSegment<ThemeMode>(value: ThemeMode.light, label: Text('亮色')),
                      ButtonSegment<ThemeMode>(value: ThemeMode.dark, label: Text('暗色')),
                    ],
                    selected: <ThemeMode>{mode},
                    onSelectionChanged: (Set<ThemeMode> selection) {
                      ref.read(themeModeProvider.notifier).setMode(selection.first);
                    },
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 12),
          Card(
            child: ListTile(
              leading: Icon(Icons.logout, color: scheme.error),
              title: Text('退出登录', style: TextStyle(color: scheme.error)),
              onTap: _signOut,
            ),
          ),
        ],
      ),
    );
  }
}
