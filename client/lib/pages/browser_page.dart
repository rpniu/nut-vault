import 'dart:async';

import 'package:dio/dio.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core/theme.dart';
import '../format/display.dart';
import '../models/resource.dart';
import '../models/upload_task.dart';
import '../services/api_service.dart';
import '../services/auth_providers.dart';
import '../services/browser_providers.dart';
import '../services/folder_transfer.dart';
import '../services/local_directory.dart';
import '../services/local_saved_providers.dart';
import '../services/local_saved_service.dart';
import '../services/providers.dart';
import '../services/upload_picker.dart';
import '../services/upload_service.dart';
import '../widgets/directory_tree.dart';
import '../widgets/glass_surface.dart';
import '../widgets/resource_views.dart';
import '../widgets/upload_panel.dart';
import 'local_saved_page.dart';
import 'preview_page.dart';
import 'search_page.dart';
import 'settings_page.dart';

/// 浏览页：宽屏采用 Finder 式侧栏 + 毛玻璃顶栏分栏布局，窄屏改为抽屉（决策 51、53）。
class BrowserPage extends ConsumerStatefulWidget {
  const BrowserPage({super.key, this.user});

  final User? user;

  @override
  ConsumerState<BrowserPage> createState() => _BrowserPageState();
}

class _BrowserPageState extends ConsumerState<BrowserPage> {
  final ScrollController _scroll = ScrollController();

  @override
  void initState() {
    super.initState();
    _scroll.addListener(_maybeLoadMore);
  }

  @override
  void dispose() {
    _scroll.removeListener(_maybeLoadMore);
    _scroll.dispose();
    super.dispose();
  }

  /// 滚动接近底部时加载下一页（决策 40）。
  void _maybeLoadMore() {
    if (!_scroll.hasClients) return;
    final ScrollPosition position = _scroll.position;
    if (position.pixels >= position.maxScrollExtent - 320) {
      ref.read(resourceListProvider.notifier).loadMore();
    }
  }

  void _openDir(Resource dir) {
    ref.read(currentPathProvider.notifier).enter(dir.path);
  }

  void _openFile(Resource file) {
    final ResourceListState? data = ref.read(resourceListProvider).value;
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => PreviewPage(
          initial: file,
          siblings: data?.items ?? const <Resource>[],
        ),
      ),
    );
  }

  void _goUp() {
    ref.read(currentPathProvider.notifier).pop();
  }

  /// 顶栏按钮与下拉手势共用同一入口，确保目录内容和目录树同步更新。
  Future<void> _refresh() async {
    ref.invalidate(directoryChildrenProvider);
    await ref.read(resourceListProvider.notifier).refresh();
  }

  /// 选择一批文件加入上传队列，目标为当前所在目录。
  Future<void> _pickAndUpload() async {
    final List<PlatformFile> picked = await FilePicker.pickFiles(dialogTitle: '选择要上传的文件');
    if (picked.isEmpty) return;

    final PickedUploads resolved = await resolvePickedEntries(
      picked
          .map(
            (PlatformFile file) => PickedEntry(
              name: file.name,
              path: file.path,
              reportedLength: file.lengthSync(),
              readLength: file.length,
              readBytes: file.readAsBytes,
            ),
          )
          .toList(),
    );

    if (resolved.skipped.isNotEmpty && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('已跳过无法读取大小或为空的文件：${resolved.skipped.join('、')}')),
      );
    }
    if (resolved.files.isEmpty) return;

    ref.read(uploadQueueProvider.notifier).enqueue(
          resolved.files,
          targetPath: ref.read(currentPathProvider),
        );
    if (mounted) await _openUploadPanel();
  }

  /// 打开上传队列面板，关闭后刷新当前目录与目录树。
  Future<void> _openUploadPanel() async {
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (BuildContext context) => const UploadPanel(),
    );
    if (!mounted) return;

    ref.invalidate(resourceListProvider);
    ref.invalidate(directoryChildrenProvider);
  }

  /// 选择本地文件夹上传，保留子目录结构。
  Future<void> _pickFolderAndUpload() async {
    if (!supportsDirectoryTransfer) {
      _notify('当前平台不支持选择文件夹');
      return;
    }

    final UploadDirectory? source;
    try {
      source = await pickUploadDirectory();
    } on UnsupportedError catch (err) {
      _notify('$err');
      return;
    }
    if (source == null || !mounted) return;

    try {
      final FolderUploadResult result = await uploadFolder(
        api: ref.read(apiServiceProvider),
        queue: ref.read(uploadQueueProvider.notifier),
        source: source,
        basePath: ref.read(currentPathProvider),
      );
      if (!mounted) return;
      if (result.queued == 0) {
        _notify('所选文件夹内没有可上传的文件');
        return;
      }
      await _openUploadPanel();
    } on ApiException catch (err) {
      if (mounted) _notify(err.message);
    } on Object catch (err) {
      if (mounted) _notify('上传文件夹失败：$err');
    }
  }

  /// 把当前目录整棵下载到用户指定的本地目录。
  Future<void> _downloadCurrentDirectory() async {
    if (!supportsDirectoryTransfer) {
      _notify('当前平台不支持选择保存目录');
      return;
    }

    final DownloadDirectory? target;
    try {
      target = await pickDownloadDirectory();
    } on UnsupportedError catch (err) {
      _notify('$err');
      return;
    }
    if (target == null || !mounted) return;

    final String path = ref.read(currentPathProvider);
    final Resource directory = Resource(
      id: '',
      type: 'dir',
      name: path == '/' ? 'nutvault' : path.split('/').last,
      path: path,
      parentPath: parentOf(path),
    );

    final CancelToken token = CancelToken();
    final ValueNotifier<DirectoryDownloadProgress> progress =
        ValueNotifier<DirectoryDownloadProgress>(
      const DirectoryDownloadProgress(done: 0, total: 0, name: ''),
    );
    unawaited(
      showDialog<void>(
        context: context,
        barrierDismissible: false,
        builder: (BuildContext context) => _DirectoryDownloadDialog(
          progress: progress,
          onCancel: token.cancel,
        ),
      ),
    );

    DirectoryDownloadSummary? summary;
    Object? failure;
    try {
      summary = await downloadDirectory(
        api: ref.read(apiServiceProvider),
        directory: directory,
        target: target,
        onProgress: (int done, int total, String name) {
          progress.value = DirectoryDownloadProgress(done: done, total: total, name: name);
        },
        cancelToken: token,
      );
    } on Object catch (err) {
      failure = err;
    }

    if (mounted && !(ModalRoute.of(context)?.isCurrent ?? true)) {
      // 只在进度对话框确实盖在上面时关闭，避免误弹出浏览页。
      Navigator.of(context).pop();
    }
    progress.dispose();
    if (!mounted) return;

    if (failure != null) {
      _notify(failure is ApiException ? failure.message : '下载失败：$failure');
      return;
    }
    if (summary == null) return;

    if (summary.canceled) {
      _notify('已取消，已下载 ${summary.files} 个文件');
    } else if (summary.failed.isNotEmpty) {
      _notify('下载完成 ${summary.files}/${summary.total} 个，失败 ${summary.failed.length} 个：${summary.failed.join('、')}');
    } else {
      _notify('已下载 ${summary.files} 个文件到 ${target.label}');
    }
  }

  void _openSearch() {
    Navigator.of(context).push(
      MaterialPageRoute<void>(builder: (_) => const SearchPage()),
    );
  }

  void _openSettings() {
    Navigator.of(context).push(
      MaterialPageRoute<void>(builder: (_) => const SettingsPage()),
    );
  }

  void _openLocalSaved() {
    Navigator.of(context).push(
      MaterialPageRoute<void>(builder: (_) => const LocalSavedPage()),
    );
  }

  void _notify(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(message), duration: const Duration(seconds: 4)),
    );
  }

  @override
  Widget build(BuildContext context) {
    final bool wide = MediaQuery.sizeOf(context).width >= 900;
    final String path = ref.watch(currentPathProvider);
    final int runningUploads =
        ref.watch(uploadQueueProvider).where((UploadTask task) => !task.state.isTerminal).length;

    // 登录过期时回到登录页。
    ref.listen<AsyncValue<ResourceListState>>(
      resourceListProvider,
      (AsyncValue<ResourceListState>? previous, AsyncValue<ResourceListState> next) {
        final Object? error = next.error;
        if (error is AuthExpiredException) {
          ref.read(authProvider.notifier).expired();
        }
      },
    );

    final Map<ShortcutActivator, VoidCallback> shortcuts = <ShortcutActivator, VoidCallback>{
      const SingleActivator(LogicalKeyboardKey.keyF, control: true): _openSearch,
      const SingleActivator(LogicalKeyboardKey.keyF, meta: true): _openSearch,
      const SingleActivator(LogicalKeyboardKey.f5): _refresh,
      const SingleActivator(LogicalKeyboardKey.keyR, control: true): _refresh,
      const SingleActivator(LogicalKeyboardKey.keyR, meta: true): _refresh,
      if (path != '/') ...<ShortcutActivator, VoidCallback>{
        const SingleActivator(LogicalKeyboardKey.arrowUp, alt: true): _goUp,
        const SingleActivator(LogicalKeyboardKey.arrowUp, meta: true): _goUp,
      },
    };

    final Widget scaffold;
    if (wide) {
      scaffold = Scaffold(
        body: Row(
          children: <Widget>[
            _desktopSidebar(),
            Expanded(
              child: _desktopWorkspace(path, runningUploads),
            ),
          ],
        ),
      );
    } else {
      final double mobileTopPadding = MediaQuery.paddingOf(context).top + kToolbarHeight + 8;
      scaffold = Scaffold(
        extendBodyBehindAppBar: true,
        appBar: PreferredSize(
          preferredSize: const Size.fromHeight(kToolbarHeight),
          child: GlassSurface(
            border: Border(
              bottom: BorderSide(color: Theme.of(context).colorScheme.outlineVariant, width: 0.8),
            ),
            child: AppBar(
              leading: Builder(
                builder: (BuildContext context) => IconButton(
                  icon: const Icon(Icons.menu_rounded),
                  tooltip: '目录',
                  onPressed: () => Scaffold.of(context).openDrawer(),
                ),
              ),
              title: Text(pathLabel(path)),
              actions: <Widget>[
                if (path != '/')
                  IconButton(
                    icon: const Icon(Icons.arrow_upward_rounded),
                    tooltip: '上一级',
                    onPressed: _goUp,
                  ),
                IconButton(
                  icon: const Icon(Icons.search_rounded),
                  tooltip: '搜索',
                  onPressed: _openSearch,
                ),
                IconButton(
                  icon: const Icon(Icons.refresh_rounded),
                  tooltip: '刷新',
                  onPressed: _refresh,
                ),
                if (runningUploads > 0) _uploadQueueButton(runningUploads),
                _moreMenu(compact: true),
              ],
            ),
          ),
        ),
        drawer: _drawer(),
        body: _content(wide: false, topPadding: mobileTopPadding),
      );
    }

    return CallbackShortcuts(
      bindings: shortcuts,
      child: Focus(autofocus: true, child: scaffold),
    );
  }

  /// 宽屏左侧 Finder 风格导航栏：品牌标识、目录树、底部用户与设置入口。
  Widget _desktopSidebar() {
    final ThemeData theme = Theme.of(context);
    final ColorScheme scheme = theme.colorScheme;
    final VaultColors vault = context.vaultColors;
    final String username = widget.user?.username ?? '已登录';

    return Container(
      width: 248,
      decoration: BoxDecoration(
        color: vault.sidebarBackground,
        border: Border(
          right: BorderSide(color: scheme.outlineVariant, width: 0.8),
        ),
      ),
      child: SafeArea(
        right: false,
        child: Column(
          children: <Widget>[
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 16, 14, 12),
              child: Row(
                children: <Widget>[
                  Container(
                    width: 30,
                    height: 30,
                    decoration: BoxDecoration(
                      gradient: const LinearGradient(
                        begin: Alignment.topLeft,
                        end: Alignment.bottomRight,
                        colors: <Color>[Color(0xFF2B8BFF), Color(0xFF005EC9)],
                      ),
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: const Icon(Icons.inventory_2_rounded, size: 17, color: Colors.white),
                  ),
                  const SizedBox(width: 10),
                  Text(
                    'NutVault',
                    style: theme.textTheme.titleMedium?.copyWith(fontSize: 16, fontWeight: FontWeight.w700),
                  ),
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 0, 12, 6),
              child: _localSavedNavTile(closeDrawer: false),
            ),
            Divider(height: 0.8, thickness: 0.8, indent: 12, endIndent: 12, color: scheme.outlineVariant),
            const Expanded(child: DirectoryTree()),
            Divider(height: 0.8, thickness: 0.8, color: scheme.outlineVariant),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
              child: Row(
                children: <Widget>[
                  CircleAvatar(
                    radius: 14,
                    backgroundColor: scheme.primary.withValues(alpha: 0.14),
                    child: Text(
                      username.isEmpty ? 'U' : username[0].toUpperCase(),
                      style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: scheme.primary),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      username,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(fontSize: 13, fontWeight: FontWeight.w500, color: scheme.onSurface),
                    ),
                  ),
                  IconButton(
                    icon: const Icon(Icons.settings_outlined, size: 19),
                    tooltip: '设置',
                    visualDensity: VisualDensity.compact,
                    onPressed: _openSettings,
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// 宽屏右侧主工作区：内容穿透悬浮毛玻璃工具栏（Liquid Glass 分层）。
  Widget _desktopWorkspace(String path, int runningUploads) {
    final ColorScheme scheme = Theme.of(context).colorScheme;
    final bool isList = ref.watch(viewModeProvider) == BrowserViewMode.list;
    const double barHeight = 56;

    return Stack(
      fit: StackFit.expand,
      children: <Widget>[
        _content(wide: true, topPadding: barHeight + 10),
        Positioned(
          top: 0,
          left: 0,
          right: 0,
          height: barHeight,
          child: GlassSurface(
            border: Border(
              bottom: BorderSide(color: scheme.outlineVariant, width: 0.8),
            ),
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: Row(
              children: <Widget>[
                const Expanded(child: BreadcrumbsBar()),
                const SizedBox(width: 12),
                if (runningUploads > 0) ...<Widget>[
                  _uploadQueueButton(runningUploads),
                  const SizedBox(width: 4),
                ],
                _toolbarIconButton(
                  icon: Icons.search_rounded,
                  tooltip: '搜索',
                  onPressed: _openSearch,
                ),
                _toolbarIconButton(
                  icon: Icons.refresh_rounded,
                  tooltip: '刷新',
                  onPressed: _refresh,
                ),
                _sortButton(),
                _toolbarIconButton(
                  icon: isList ? Icons.grid_view : Icons.view_list,
                  tooltip: '切换视图',
                  onPressed: () => ref.read(viewModeProvider.notifier).toggle(),
                ),
                _moreMenu(compact: false),
                const SizedBox(width: 8),
                FilledButton.icon(
                  style: FilledButton.styleFrom(
                    minimumSize: const Size(0, 36),
                    padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(999)),
                    textStyle: const TextStyle(fontSize: 13.5, fontWeight: FontWeight.w600),
                  ),
                  onPressed: _pickAndUpload,
                  icon: const Icon(Icons.upload_file_rounded, size: 17),
                  label: const Text('上传'),
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }

  Widget _toolbarIconButton({
    required IconData icon,
    required String tooltip,
    required VoidCallback onPressed,
  }) {
    return IconButton(
      icon: Icon(icon, size: 20),
      tooltip: tooltip,
      visualDensity: VisualDensity.compact,
      onPressed: onPressed,
    );
  }

  Widget _uploadQueueButton(int runningUploads) {
    return IconButton(
      tooltip: '上传队列',
      visualDensity: VisualDensity.compact,
      onPressed: _openUploadPanel,
      icon: Badge(
        label: Text('$runningUploads'),
        child: const Icon(Icons.cloud_upload_outlined, size: 20),
      ),
    );
  }

  /// 收纳低频操作至“更多”菜单，保持顶栏克制清爽。
  Widget _moreMenu({required bool compact}) {
    return PopupMenuButton<String>(
      tooltip: '更多操作',
      icon: const Icon(Icons.more_horiz_rounded, size: 20),
      onSelected: (String value) {
        switch (value) {
          case 'upload':
            _pickAndUpload();
            break;
          case 'upload_folder':
            _pickFolderAndUpload();
            break;
          case 'download_dir':
            _downloadCurrentDirectory();
            break;
          case 'toggle_view':
            ref.read(viewModeProvider.notifier).toggle();
            break;
          case 'sort_name':
            _applySort('name');
            break;
          case 'sort_modified':
            _applySort('modified');
            break;
          case 'sort_size':
            _applySort('size');
            break;
          case 'settings':
            _openSettings();
            break;
        }
      },
      itemBuilder: (BuildContext context) => <PopupMenuEntry<String>>[
        if (compact) ...<PopupMenuEntry<String>>[
          const PopupMenuItem<String>(
            value: 'upload',
            child: _MenuEntry(icon: Icons.upload_file_rounded, label: '上传文件'),
          ),
          PopupMenuItem<String>(
            value: 'toggle_view',
            child: _MenuEntry(
              icon: ref.read(viewModeProvider) == BrowserViewMode.list ? Icons.grid_view : Icons.view_list,
              label: ref.read(viewModeProvider) == BrowserViewMode.list ? '网格视图' : '列表视图',
            ),
          ),
          const PopupMenuDivider(),
          const PopupMenuItem<String>(
            value: 'sort_name',
            child: _MenuEntry(icon: Icons.sort_by_alpha_rounded, label: '按名称排序'),
          ),
          const PopupMenuItem<String>(
            value: 'sort_modified',
            child: _MenuEntry(icon: Icons.schedule_rounded, label: '按修改时间排序'),
          ),
          const PopupMenuItem<String>(
            value: 'sort_size',
            child: _MenuEntry(icon: Icons.data_usage_rounded, label: '按大小排序'),
          ),
        ],
        if (supportsDirectoryTransfer) ...<PopupMenuEntry<String>>[
          if (compact) const PopupMenuDivider(),
          const PopupMenuItem<String>(
            value: 'upload_folder',
            child: _MenuEntry(icon: Icons.drive_folder_upload_rounded, label: '上传文件夹'),
          ),
          const PopupMenuItem<String>(
            value: 'download_dir',
            child: _MenuEntry(icon: Icons.cloud_download_outlined, label: '下载当前目录'),
          ),
        ],
        if (compact) ...<PopupMenuEntry<String>>[
          const PopupMenuDivider(),
          const PopupMenuItem<String>(
            value: 'settings',
            child: _MenuEntry(icon: Icons.settings_outlined, label: '设置'),
          ),
        ],
      ],
    );
  }

  void _applySort(String field) {
    final SortOption sort = ref.read(sortProvider);
    final SortNotifier notifier = ref.read(sortProvider.notifier);
    if (sort.field == field) {
      notifier.toggleOrder();
    } else {
      notifier.setField(field);
    }
  }

  Widget _drawer() {
    final ColorScheme scheme = Theme.of(context).colorScheme;
    return Drawer(
      backgroundColor: context.vaultColors.sidebarBackground,
      child: SafeArea(
        child: Column(
          children: <Widget>[
            ListTile(
              leading: Container(
                width: 34,
                height: 34,
                decoration: BoxDecoration(
                  gradient: const LinearGradient(
                    begin: Alignment.topLeft,
                    end: Alignment.bottomRight,
                    colors: <Color>[Color(0xFF2B8BFF), Color(0xFF005EC9)],
                  ),
                  borderRadius: BorderRadius.circular(9),
                ),
                child: const Icon(Icons.inventory_2_rounded, size: 19, color: Colors.white),
              ),
              title: Text('NutVault', style: Theme.of(context).textTheme.titleMedium),
              subtitle: Text(widget.user?.username ?? ''),
              trailing: IconButton(
                icon: const Icon(Icons.settings_outlined),
                tooltip: '设置',
                onPressed: () {
                  Navigator.of(context).pop();
                  _openSettings();
                },
              ),
            ),
            Divider(height: 0.8, thickness: 0.8, color: scheme.outlineVariant),
            Padding(
              padding: const EdgeInsets.fromLTRB(8, 6, 8, 2),
              child: _localSavedNavTile(closeDrawer: true),
            ),
            Divider(height: 0.8, thickness: 0.8, indent: 12, endIndent: 12, color: scheme.outlineVariant),
            Expanded(
              child: DirectoryTree(onSelected: () => Navigator.of(context).pop()),
            ),
            Divider(height: 0.8, thickness: 0.8, color: scheme.outlineVariant),
            ListTile(
              leading: Icon(Icons.logout_rounded, color: scheme.error),
              title: Text('退出登录', style: TextStyle(color: scheme.error, fontWeight: FontWeight.w500)),
              onTap: () async {
                Navigator.of(context).pop();
                await ref.read(authProvider.notifier).signOut();
              },
            ),
          ],
        ),
      ),
    );
  }

  Widget _localSavedNavTile({required bool closeDrawer}) {
    final ColorScheme scheme = Theme.of(context).colorScheme;
    final VaultColors vault = context.vaultColors;
    final int savedCount = ref.watch(localSavedProvider).value?.length ?? 0;
    return Material(
      type: MaterialType.transparency,
      child: ListTile(
        dense: true,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
        leading: SquircleIconBadge(
          icon: Icons.lock_outline_rounded,
          color: vault.archiveTint,
          size: 26,
          iconSize: 15,
        ),
        title: const Text('本地已保存', style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w600)),
        trailing: savedCount > 0
            ? Container(
                padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                decoration: BoxDecoration(
                  color: scheme.primary.withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(999),
                ),
                child: Text(
                  '$savedCount',
                  style: TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w600,
                    color: scheme.primary,
                    fontFeatures: const <FontFeature>[FontFeature.tabularFigures()],
                  ),
                ),
              )
            : Icon(Icons.chevron_right_rounded, size: 17, color: scheme.onSurfaceVariant),
        onTap: () {
          if (closeDrawer) Navigator.of(context).pop();
          _openLocalSaved();
        },
      ),
    );
  }

  Widget _content({required bool wide, required double topPadding}) {
    final AsyncValue<ResourceListState> async = ref.watch(resourceListProvider);
    final String path = ref.watch(currentPathProvider);
    final List<SavedResource> savedItems = ref.watch(localSavedProvider).value ?? const <SavedResource>[];
    final bool showSavedHeader = path == '/';

    return RefreshIndicator(
      edgeOffset: topPadding,
      onRefresh: _refresh,
      child: async.when(
        loading: () => const Center(child: CircularProgressIndicator()),
        error: (Object error, StackTrace _) => _errorView(error, topPadding: topPadding),
        data: (ResourceListState data) {
          if (!showSavedHeader) {
            return _listView(data, topPadding: topPadding);
          }
          return Column(
            children: <Widget>[
              Padding(
                padding: EdgeInsets.fromLTRB(16, topPadding + 4, 16, 4),
                child: _localSavedHomeHeader(savedItems),
              ),
              Expanded(child: _listView(data, topPadding: 4)),
            ],
          );
        },
      ),
    );
  }

  /// 主页顶部「本地已保存」标题入口：直达应用私有目录资源管理与批量导出。
  Widget _localSavedHomeHeader(List<SavedResource> items) {
    final ColorScheme scheme = Theme.of(context).colorScheme;
    final VaultColors vault = context.vaultColors;
    return InkWell(
      borderRadius: BorderRadius.circular(12),
      onTap: _openLocalSaved,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
        decoration: BoxDecoration(
          color: scheme.surfaceContainerLow,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: scheme.outlineVariant, width: 0.8),
        ),
        child: Row(
          children: <Widget>[
            SquircleIconBadge(
              icon: Icons.lock_outline_rounded,
              color: vault.archiveTint,
              size: 26,
              iconSize: 15,
            ),
            const SizedBox(width: 10),
            const Text('本地已保存', style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w600)),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                items.isEmpty ? '应用私有目录 · 暂无文件' : '${items.length} 个资源 · 仅本地私有可见',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 12,
                  color: scheme.onSurfaceVariant,
                  fontFeatures: const <FontFeature>[FontFeature.tabularFigures()],
                ),
              ),
            ),
            Icon(Icons.chevron_right_rounded, size: 18, color: scheme.onSurfaceVariant),
          ],
        ),
      ),
    );
  }

  Widget _errorView(Object error, {required double topPadding}) {
    final String message = error is ApiException ? error.message : '$error';
    final bool expired = error is AuthExpiredException;
    final ColorScheme scheme = Theme.of(context).colorScheme;

    return ListView(
      padding: EdgeInsets.fromLTRB(24, topPadding + 16, 24, 24),
      children: <Widget>[
        const SizedBox(height: 80),
        Center(
          child: SquircleIconBadge(
            icon: Icons.cloud_off_rounded,
            color: scheme.error,
            size: 64,
            iconSize: 30,
          ),
        ),
        const SizedBox(height: 16),
        Text(
          message,
          textAlign: TextAlign.center,
          style: TextStyle(fontSize: 15, color: scheme.onSurface),
        ),
        const SizedBox(height: 20),
        Center(
          child: FilledButton(
            onPressed: expired
                ? () => ref.read(authProvider.notifier).expired()
                : () => ref.read(resourceListProvider.notifier).refresh(),
            child: Text(expired ? '重新登录' : '重试'),
          ),
        ),
      ],
    );
  }

  Widget _listView(ResourceListState data, {required double topPadding}) {
    final ColorScheme scheme = Theme.of(context).colorScheme;
    if (data.items.isEmpty) {
      return ListView(
        padding: EdgeInsets.fromLTRB(24, topPadding + 16, 24, 24),
        children: <Widget>[
          const SizedBox(height: 90),
          Center(
            child: SquircleIconBadge(
              icon: Icons.folder_open_rounded,
              color: scheme.primary,
              size: 68,
              iconSize: 34,
            ),
          ),
          const SizedBox(height: 16),
          Text(
            '该目录为空',
            textAlign: TextAlign.center,
            style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600, color: scheme.onSurface),
          ),
          const SizedBox(height: 6),
          Text(
            '当前目录还没有文件或子文件夹',
            textAlign: TextAlign.center,
            style: TextStyle(fontSize: 13.5, color: scheme.onSurfaceVariant),
          ),
          const SizedBox(height: 20),
          Center(
            child: FilledButton.icon(
              onPressed: _pickAndUpload,
              icon: const Icon(Icons.upload_file_rounded, size: 18),
              label: const Text('上传文件'),
            ),
          ),
        ],
      );
    }

    final Map<String, String> headers = _imageHeaders();
    final ApiService api = ref.read(apiServiceProvider);

    return Column(
      children: <Widget>[
        Expanded(
          child: ref.watch(viewModeProvider) == BrowserViewMode.list
              ? ResourceListView(
                  items: data.items,
                  controller: _scroll,
                  onOpenDir: _openDir,
                  onOpenFile: _openFile,
                  topPadding: topPadding,
                )
              : ResourceGridView(
                  items: data.items,
                  controller: _scroll,
                  thumbnailUrl: api.thumbnailUrl,
                  imageHeaders: headers,
                  onOpenDir: _openDir,
                  onOpenFile: _openFile,
                  topPadding: topPadding,
                ),
        ),
        if (data.loadingMore)
          const Padding(
            padding: EdgeInsets.symmetric(vertical: 12),
            child: SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2)),
          )
        else if (!data.hasMore)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 10),
            child: Text(
              '共 ${data.total} 项',
              style: TextStyle(
                fontSize: 12,
                color: scheme.onSurfaceVariant,
                fontFeatures: const <FontFeature>[FontFeature.tabularFigures()],
              ),
            ),
          ),
      ],
    );
  }

  Map<String, String> _imageHeaders() {
    final String? token = ref.read(prefsProvider).accessToken;
    if (token == null || token.isEmpty) return const <String, String>{};
    return <String, String>{'Authorization': 'Bearer $token'};
  }

  Widget _sortButton() {
    final SortOption sort = ref.watch(sortProvider);

    return PopupMenuButton<String>(
      tooltip: '排序',
      icon: const Icon(Icons.sort, size: 20),
      onSelected: _applySort,
      itemBuilder: (BuildContext context) => <PopupMenuEntry<String>>[
        _sortItem('name', '名称', sort),
        _sortItem('modified', '修改时间', sort),
        _sortItem('size', '大小', sort),
      ],
    );
  }

  PopupMenuItem<String> _sortItem(String field, String label, SortOption sort) {
    final bool active = sort.field == field;
    final ColorScheme scheme = Theme.of(context).colorScheme;
    return PopupMenuItem<String>(
      value: field,
      child: Row(
        children: <Widget>[
          Expanded(
            child: Text(
              label,
              style: TextStyle(
                fontWeight: active ? FontWeight.w600 : FontWeight.w400,
                color: active ? scheme.primary : scheme.onSurface,
              ),
            ),
          ),
          if (active)
            Icon(
              sort.ascending ? Icons.arrow_upward_rounded : Icons.arrow_downward_rounded,
              size: 16,
              color: scheme.primary,
            ),
        ],
      ),
    );
  }
}

class _MenuEntry extends StatelessWidget {
  const _MenuEntry({required this.icon, required this.label});

  final IconData icon;
  final String label;

  @override
  Widget build(BuildContext context) {
    return Row(
      children: <Widget>[
        Icon(icon, size: 18, color: Theme.of(context).colorScheme.onSurfaceVariant),
        const SizedBox(width: 10),
        Text(label),
      ],
    );
  }
}

/// 整目录下载的进度对话框：先统计文件数，再逐个下载。
class _DirectoryDownloadDialog extends StatelessWidget {
  const _DirectoryDownloadDialog({required this.progress, required this.onCancel});

  final ValueNotifier<DirectoryDownloadProgress> progress;
  final VoidCallback onCancel;

  @override
  Widget build(BuildContext context) {
    final ColorScheme scheme = Theme.of(context).colorScheme;
    return AlertDialog(
      title: const Text('下载目录'),
      content: ValueListenableBuilder<DirectoryDownloadProgress>(
        valueListenable: progress,
        builder: (BuildContext context, DirectoryDownloadProgress value, Widget? child) {
          final bool counting = value.total <= 0;
          return Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              ClipRRect(
                borderRadius: BorderRadius.circular(999),
                child: LinearProgressIndicator(
                  minHeight: 6,
                  value: counting ? null : value.done / value.total,
                ),
              ),
              const SizedBox(height: 14),
              Text(
                counting ? '正在统计文件…' : '${value.done} / ${value.total} 个文件',
                style: const TextStyle(
                  fontSize: 13.5,
                  fontWeight: FontWeight.w500,
                  fontFeatures: <FontFeature>[FontFeature.tabularFigures()],
                ),
              ),
              if (value.name.isNotEmpty) ...<Widget>[
                const SizedBox(height: 4),
                Text(
                  value.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant),
                ),
              ],
            ],
          );
        },
      ),
      actions: <Widget>[
        TextButton(onPressed: onCancel, child: const Text('取消')),
      ],
    );
  }
}
