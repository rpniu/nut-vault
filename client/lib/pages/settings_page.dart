import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../core/constants.dart';
import '../core/theme.dart';
import '../format/display.dart';
import '../models/resource.dart';
import '../services/api_service.dart';
import '../services/auth_providers.dart';
import '../services/local_saved_providers.dart';
import '../services/local_saved_service.dart';
import '../services/providers.dart';
import '../services/update_providers.dart';
import '../services/update_service.dart';
import '../widgets/glass_surface.dart';
import 'local_saved_page.dart';

/// 设置页：Apple Inset Grouped 风格，包含服务端地址、外观主题、本地已保存、版本更新与退出登录（决策 58、61）。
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

  void _openLocalSaved() {
    Navigator.of(context).push(
      MaterialPageRoute<void>(builder: (_) => const LocalSavedPage()),
    );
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
    final UpdateState updateState = ref.watch(updateControllerProvider);
    final UpdateController updateController = ref.read(updateControllerProvider.notifier);
    final String? ignoredVersion = ref.watch(ignoredUpdateVersionProvider);
    final AsyncValue<List<SavedResource>> savedAsync = ref.watch(localSavedProvider);
    final List<SavedResource> savedItems = savedAsync.value ?? const <SavedResource>[];
    final int savedBytes = savedItems.fold<int>(0, (int sum, SavedResource e) => sum + e.size);

    final bool isOk = (_message?.startsWith('连接成功') ?? false) || _message == '地址已保存';
    final bool isDevBuild = kAppVersion == '0.0.0-dev' || kAppVersion.endsWith('-dev');
    final UpdateCheckResult? updateResult = updateState.result;
    final bool isCurrentIgnored = updateResult?.hasUpdate == true &&
        ignoredVersion != null &&
        normalizeVersion(ignoredVersion) == updateResult!.release.version;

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
              _sectionHeader('本地已保存'),
              Card(
                clipBehavior: Clip.antiAlias,
                child: ListTile(
                  leading: SquircleIconBadge(
                    icon: Icons.lock_outline_rounded,
                    color: vault.archiveTint,
                    size: 32,
                    iconSize: 17,
                  ),
                  title: const Text('应用私有目录资源', style: TextStyle(fontSize: 15, fontWeight: FontWeight.w600)),
                  subtitle: Text(
                    savedAsync.isLoading
                        ? '正在统计…'
                        : savedItems.isEmpty
                            ? '暂无已保存资源，支持批量另存为或导出'
                            : '已保存 ${savedItems.length} 个资源 · ${formatBytes(savedBytes)}（不公开）',
                    style: TextStyle(
                      fontSize: 12.5,
                      color: scheme.onSurfaceVariant,
                      fontFeatures: const <FontFeature>[FontFeature.tabularFigures()],
                    ),
                  ),
                  trailing: const Icon(Icons.chevron_right_rounded),
                  onTap: _openLocalSaved,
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
                          if (isDevBuild && updateResult == null && !updateState.checking)
                            StatusPill(
                              label: '开发版',
                              color: vault.archiveTint,
                              icon: Icons.code_rounded,
                            )
                          else if (updateResult != null && !updateResult.hasUpdate && !updateState.checking)
                            StatusPill(
                              label: '已是最新',
                              color: vault.success,
                              icon: Icons.check_circle_rounded,
                            )
                          else if (updateResult != null && updateResult.hasUpdate && !updateState.checking)
                            StatusPill(
                              label: isCurrentIgnored
                                  ? '已忽略 v${updateResult.release.version}'
                                  : 'v${updateResult.release.version}',
                              color: isCurrentIgnored ? scheme.onSurfaceVariant : scheme.primary,
                              icon: isCurrentIgnored
                                  ? Icons.notifications_off_outlined
                                  : Icons.new_releases_rounded,
                            ),
                        ],
                      ),
                      if (isDevBuild) ...<Widget>[
                        const SizedBox(height: 10),
                        Text(
                          '当前为本地开发构建（$kAppVersion），仍可正常测试更新检查与下载流程。',
                          style: TextStyle(fontSize: 12, color: vault.archiveTint, height: 1.4),
                        ),
                      ],
                      if (updateResult?.hasUpdate == true) ...<Widget>[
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
                                '发现新版本 v${updateResult!.release.version}',
                                style: const TextStyle(fontSize: 13.5, fontWeight: FontWeight.w600),
                              ),
                              if (updateResult.asset != null) ...<Widget>[
                                const SizedBox(height: 4),
                                Text(
                                  '${updateResult.asset!.name} · ${formatBytes(updateResult.asset!.size)}',
                                  style: TextStyle(
                                    fontSize: 12,
                                    color: scheme.onSurfaceVariant,
                                    fontFeatures: const <FontFeature>[FontFeature.tabularFigures()],
                                  ),
                                ),
                              ],
                              if (updateResult.release.body.trim().isNotEmpty) ...<Widget>[
                                const SizedBox(height: 8),
                                ConstrainedBox(
                                  constraints: const BoxConstraints(maxHeight: 120),
                                  child: SingleChildScrollView(
                                    child: Text(
                                      updateResult.release.body.trim(),
                                      style: TextStyle(fontSize: 12.5, color: scheme.onSurfaceVariant, height: 1.45),
                                    ),
                                  ),
                                ),
                              ],
                            ],
                          ),
                        ),
                      ],
                      if (updateState.downloading) ...<Widget>[
                        const SizedBox(height: 12),
                        ClipRRect(
                          borderRadius: BorderRadius.circular(999),
                          child: LinearProgressIndicator(
                            minHeight: 5,
                            value: updateState.progress == 0 ? null : updateState.progress,
                          ),
                        ),
                        const SizedBox(height: 6),
                        Text(
                          updateState.progress == 0
                              ? '正在连接下载…（离开此页不影响下载）'
                              : '已下载 ${(updateState.progress * 100).toStringAsFixed(0)}% · 离开此页仍会在后台继续',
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
                          if (updateState.downloading)
                            OutlinedButton.icon(
                              onPressed: updateController.cancelDownload,
                              icon: const Icon(Icons.close_rounded, size: 17),
                              label: const Text('取消下载'),
                            )
                          else ...<Widget>[
                            OutlinedButton.icon(
                              onPressed: updateState.checking ? null : updateController.checkManually,
                              icon: updateState.checking
                                  ? const SizedBox(
                                      width: 14,
                                      height: 14,
                                      child: CircularProgressIndicator(strokeWidth: 2),
                                    )
                                  : const Icon(Icons.refresh_rounded, size: 17),
                              label: Text(updateState.checking ? '检查中…' : '检查更新'),
                            ),
                            if (updateResult?.hasUpdate == true && updateResult?.asset != null)
                              FilledButton.icon(
                                onPressed: updateController.startDownload,
                                icon: const Icon(Icons.download_rounded, size: 17),
                                label: const Text('下载更新'),
                              ),
                            if (updateResult?.hasUpdate == true)
                              TextButton.icon(
                                onPressed: () => isCurrentIgnored
                                    ? updateController.clearIgnoredVersion()
                                    : updateController.ignoreVersion(updateResult!.release.version),
                                icon: Icon(
                                  isCurrentIgnored
                                      ? Icons.notifications_active_outlined
                                      : Icons.notifications_off_outlined,
                                  size: 17,
                                ),
                                label: Text(isCurrentIgnored ? '取消忽略' : '忽略此版本'),
                              ),
                            if (updateState.savedPath != null)
                              FilledButton.tonalIcon(
                                onPressed: updateController.openSavedLocation,
                                icon: const Icon(Icons.folder_open_rounded, size: 17),
                                label: const Text('一键打开'),
                              ),
                          ],
                        ],
                      ),
                      if (updateState.message != null) ...<Widget>[
                        const SizedBox(height: 10),
                        Text(
                          updateState.savedPath != null
                              ? '${updateState.message}\n${updateState.savedPath}'
                              : updateState.message!,
                          style: TextStyle(
                            fontSize: 12.5,
                            fontWeight: FontWeight.w500,
                            color: updateState.error
                                ? scheme.error
                                : (updateState.savedPath != null || updateResult?.hasUpdate == false)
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
