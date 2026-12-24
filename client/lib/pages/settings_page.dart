import 'package:dio/dio.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core/constants.dart';
import '../core/theme.dart';
import '../format/display.dart';
import '../models/resource.dart';
import '../services/api_service.dart';
import '../services/auth_providers.dart';
import '../services/providers.dart';
import '../services/update_service.dart';
import '../widgets/glass_surface.dart';

/// 设置页：Apple Inset Grouped 风格，包含服务端地址、外观主题与退出登录（决策 58、61）。
class SettingsPage extends ConsumerStatefulWidget {
  const SettingsPage({super.key});

  @override
  ConsumerState<SettingsPage> createState() => _SettingsPageState();
}

class _SettingsPageState extends ConsumerState<SettingsPage> {
  late final TextEditingController _serverController;
  final UpdateService _updateService = UpdateService();
  String? _message;
  bool _testing = false;
  ServerHealth? _health;

  bool _checkingUpdate = false;
  bool _downloadingUpdate = false;
  double _downloadProgress = 0;
  CancelToken? _downloadCancel;
  UpdateCheckResult? _updateResult;
  String? _updateMessage;
  String? _savedUpdatePath;

  @override
  void initState() {
    super.initState();
    _serverController = TextEditingController(text: ref.read(prefsProvider).serverUrl);
    Future.microtask(_loadHealth);
  }

  @override
  void dispose() {
    _downloadCancel?.cancel();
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

  Future<void> _checkUpdate() async {
    if (_checkingUpdate || _downloadingUpdate) return;
    setState(() {
      _checkingUpdate = true;
      _updateMessage = null;
      _savedUpdatePath = null;
    });
    try {
      final UpdateCheckResult result = await _updateService.checkForUpdate();
      if (!mounted) return;
      setState(() {
        _updateResult = result;
        if (!result.hasUpdate) {
          _updateMessage = '当前已是最新版本';
        } else if (result.asset == null) {
          _updateMessage = '发现新版本 v${result.release.version}，但未找到当前平台的安装包';
        }
      });
    } on UpdateException catch (err) {
      if (!mounted) return;
      setState(() => _updateMessage = err.message);
    } finally {
      if (mounted) setState(() => _checkingUpdate = false);
    }
  }

  Future<void> _downloadUpdate() async {
    final ReleaseAsset? asset = _updateResult?.asset;
    if (asset == null || _downloadingUpdate) return;
    final CancelToken cancelToken = CancelToken();
    _downloadCancel = cancelToken;
    setState(() {
      _downloadingUpdate = true;
      _downloadProgress = 0;
      _updateMessage = null;
      _savedUpdatePath = null;
    });
    try {
      final String? saved = await _updateService.downloadAsset(
        asset,
        cancelToken: cancelToken,
        onProgress: (int received, int total) {
          if (!mounted || total <= 0) return;
          setState(() => _downloadProgress = received / total);
        },
      );
      if (!mounted) return;
      if (saved == null) {
        setState(() => _updateMessage = '已取消下载');
      } else {
        setState(() {
          _savedUpdatePath = saved;
          _updateMessage = '安装包已保存，请前往打开并完成更新';
        });
      }
    } on UpdateException catch (err) {
      if (!mounted) return;
      setState(() => _updateMessage = err.message);
    } finally {
      _downloadCancel = null;
      if (mounted) setState(() => _downloadingUpdate = false);
    }
  }

  void _cancelUpdateDownload() {
    _downloadCancel?.cancel();
  }

  Future<void> _signOut() async {
    final bool? confirmed = await showDialog<bool>(
      context: context,
      builder: (BuildContext context) => AlertDialog(
        title: const Text('退出登录'),
        content: const Text('退出后需要重新输入账号密码。'),
        actions: <Widget>[
          TextButton(onPressed: () => Navigator.of(context).pop(false), child: const Text('取消')),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: Theme.of(context).colorScheme.error),
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('退出'),
          ),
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
    final VaultColors vault = context.vaultColors;
    final ThemeMode mode = ref.watch(themeModeProvider);
    final bool isOk = (_message?.startsWith('连接成功') ?? false) || _message == '地址已保存';

    return Scaffold(
      extendBodyBehindAppBar: true,
      appBar: PreferredSize(
        preferredSize: const Size.fromHeight(kToolbarHeight),
        child: GlassSurface(
          border: Border(bottom: BorderSide(color: scheme.outlineVariant, width: 0.8)),
          child: AppBar(title: const Text('设置')),
        ),
      ),
      body: Align(
        alignment: Alignment.topCenter,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 680),
          child: ListView(
            padding: EdgeInsets.fromLTRB(16, MediaQuery.paddingOf(context).top + kToolbarHeight + 12, 16, 32),
            children: <Widget>[
              _sectionHeader('服务端'),
              Card(
                child: Padding(
                  padding: const EdgeInsets.all(16),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      Row(
                        children: <Widget>[
                          SquircleIconBadge(
                            icon: Icons.dns_rounded,
                            color: scheme.primary,
                            size: 32,
                            iconSize: 17,
                          ),
                          const SizedBox(width: 10),
                          const Text('连接地址', style: TextStyle(fontSize: 15, fontWeight: FontWeight.w600)),
                          const Spacer(),
                          if (_health != null)
                            StatusPill(
                              label: '在线 · ${_health!.version}',
                              color: vault.success,
                              icon: Icons.circle,
                            ),
                        ],
                      ),
                      const SizedBox(height: 14),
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
                        const SizedBox(height: 10),
                        Text(
                          _message!,
                          style: TextStyle(
                            fontSize: 13,
                            fontWeight: FontWeight.w500,
                            color: isOk ? vault.success : scheme.error,
                          ),
                        ),
                      ],
                      if (_health != null) ...<Widget>[
                        const SizedBox(height: 10),
                        Text(
                          '资源 ${_health!.resourceCount} 个 · 待审核 ${_health!.pendingCount} 个',
                          style: TextStyle(
                            color: scheme.onSurfaceVariant,
                            fontSize: 12.5,
                            fontFeatures: const <FontFeature>[FontFeature.tabularFigures()],
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 20),
              _sectionHeader('外观'),
              Card(
                child: Padding(
                  padding: const EdgeInsets.all(16),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: <Widget>[
                      Row(
                        children: <Widget>[
                          SquircleIconBadge(
                            icon: Icons.brightness_6_rounded,
                            color: vault.videoTint,
                            size: 32,
                            iconSize: 17,
                          ),
                          const SizedBox(width: 10),
                          const Text('主题模式', style: TextStyle(fontSize: 15, fontWeight: FontWeight.w600)),
                        ],
                      ),
                      const SizedBox(height: 14),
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
              const SizedBox(height: 20),
              _sectionHeader('版本与更新'),
              Card(
                child: Padding(
                  padding: const EdgeInsets.all(16),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: <Widget>[
                      Row(
                        children: <Widget>[
                          SquircleIconBadge(
                            icon: Icons.system_update_rounded,
                            color: vault.textTint,
                            size: 32,
                            iconSize: 17,
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: <Widget>[
                                const Text('客户端版本', style: TextStyle(fontSize: 15, fontWeight: FontWeight.w600)),
                                Text(
                                  kAppBuildNumber != '0'
                                      ? 'v$kAppVersion (#$kAppBuildNumber) · GitHub Releases'
                                      : 'v$kAppVersion · GitHub Releases',
                                  style: TextStyle(
                                    fontSize: 12,
                                    color: scheme.onSurfaceVariant,
                                    fontFeatures: const <FontFeature>[FontFeature.tabularFigures()],
                                  ),
                                ),
                              ],
                            ),
                          ),
                          if (_updateResult != null && !_updateResult!.hasUpdate && !_checkingUpdate)
                            StatusPill(
                              label: '已是最新',
                              color: vault.success,
                              icon: Icons.check_circle_rounded,
                            )
                          else if (_updateResult?.hasUpdate == true && !_checkingUpdate)
                            StatusPill(
                              label: 'v${_updateResult!.release.version}',
                              color: scheme.primary,
                              icon: Icons.new_releases_rounded,
                            ),
                        ],
                      ),
                      if (_updateResult?.hasUpdate == true) ...<Widget>[
                        const SizedBox(height: 12),
                        Container(
                          padding: const EdgeInsets.all(12),
                          decoration: BoxDecoration(
                            color: scheme.surfaceContainerLow,
                            borderRadius: BorderRadius.circular(12),
                            border: Border.all(color: scheme.outlineVariant, width: 0.8),
                          ),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: <Widget>[
                              Text(
                                '发现新版本 v${_updateResult!.release.version}',
                                style: const TextStyle(fontSize: 13.5, fontWeight: FontWeight.w600),
                              ),
                              if (_updateResult!.asset != null) ...<Widget>[
                                const SizedBox(height: 4),
                                Text(
                                  '${_updateResult!.asset!.name} · ${formatBytes(_updateResult!.asset!.size)}',
                                  style: TextStyle(
                                    fontSize: 12,
                                    color: scheme.onSurfaceVariant,
                                    fontFeatures: const <FontFeature>[FontFeature.tabularFigures()],
                                  ),
                                ),
                              ],
                              if (_updateResult!.release.body.trim().isNotEmpty) ...<Widget>[
                                const SizedBox(height: 8),
                                ConstrainedBox(
                                  constraints: const BoxConstraints(maxHeight: 120),
                                  child: SingleChildScrollView(
                                    child: Text(
                                      _updateResult!.release.body.trim(),
                                      style: TextStyle(fontSize: 12.5, color: scheme.onSurfaceVariant, height: 1.45),
                                    ),
                                  ),
                                ),
                              ],
                            ],
                          ),
                        ),
                      ],
                      if (_downloadingUpdate) ...<Widget>[
                        const SizedBox(height: 12),
                        ClipRRect(
                          borderRadius: BorderRadius.circular(999),
                          child: LinearProgressIndicator(
                            minHeight: 5,
                            value: _downloadProgress == 0 ? null : _downloadProgress,
                          ),
                        ),
                        const SizedBox(height: 6),
                        Text(
                          _downloadProgress == 0
                              ? '正在连接下载…'
                              : '已下载 ${(_downloadProgress * 100).toStringAsFixed(0)}%',
                          style: TextStyle(
                            fontSize: 12,
                            color: scheme.onSurfaceVariant,
                            fontFeatures: const <FontFeature>[FontFeature.tabularFigures()],
                          ),
                        ),
                      ],
                      const SizedBox(height: 12),
                      Wrap(
                        spacing: 8,
                        runSpacing: 8,
                        children: <Widget>[
                          if (_downloadingUpdate)
                            OutlinedButton.icon(
                              onPressed: _cancelUpdateDownload,
                              icon: const Icon(Icons.close_rounded, size: 17),
                              label: const Text('取消下载'),
                            )
                          else ...<Widget>[
                            OutlinedButton.icon(
                              onPressed: _checkingUpdate ? null : _checkUpdate,
                              icon: _checkingUpdate
                                  ? const SizedBox(
                                      width: 14,
                                      height: 14,
                                      child: CircularProgressIndicator(strokeWidth: 2),
                                    )
                                  : const Icon(Icons.refresh_rounded, size: 17),
                              label: Text(_checkingUpdate ? '检查中…' : '检查更新'),
                            ),
                            if (_updateResult?.hasUpdate == true && _updateResult?.asset != null)
                              FilledButton.icon(
                                onPressed: _downloadUpdate,
                                icon: const Icon(Icons.download_rounded, size: 17),
                                label: const Text('下载更新'),
                              ),
                          ],
                        ],
                      ),
                      if (_updateMessage != null) ...<Widget>[
                        const SizedBox(height: 10),
                        Text(
                          _savedUpdatePath != null ? '$_updateMessage\n$_savedUpdatePath' : _updateMessage!,
                          style: TextStyle(
                            fontSize: 12.5,
                            fontWeight: FontWeight.w500,
                            color: (_savedUpdatePath != null || _updateResult?.hasUpdate == false)
                                ? vault.success
                                : scheme.onSurfaceVariant,
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 20),
              _sectionHeader('账号'),
              Card(
                clipBehavior: Clip.antiAlias,
                child: ListTile(
                  leading: SquircleIconBadge(
                    icon: Icons.logout_rounded,
                    color: scheme.error,
                    size: 32,
                    iconSize: 17,
                  ),
                  title: Text(
                    '退出登录',
                    style: TextStyle(color: scheme.error, fontWeight: FontWeight.w600, fontSize: 15),
                  ),
                  onTap: _signOut,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _sectionHeader(String title) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(6, 4, 6, 8),
      child: Text(
        title,
        style: TextStyle(
          fontSize: 12,
          fontWeight: FontWeight.w600,
          letterSpacing: 0.4,
          color: Theme.of(context).colorScheme.onSurfaceVariant,
        ),
      ),
    );
  }
}
