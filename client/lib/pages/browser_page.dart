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
import '../services/app_lifecycle.dart';
import '../services/auth_providers.dart';
import '../services/browser_providers.dart';
import '../services/download_service.dart';
import '../services/folder_transfer.dart';
import '../services/local_directory.dart';
import '../services/local_saved_providers.dart';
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
  final GlobalKey<ScaffoldState> _scaffoldKey = GlobalKey<ScaffoldState>();
  final ScrollController _scroll = ScrollController();
  DateTime? _lastBackAt;
  double _horizontalDragDx = 0;
  final Set<String> _selectedIds = <String>{};
  bool _batchDownloading = false;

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
    if (_selectedIds.isNotEmpty) setState(() => _selectedIds.clear());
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
    if (_selectedIds.isNotEmpty) setState(() => _selectedIds.clear());
    ref.read(currentPathProvider.notifier).goBack();
  }

  /// 双层返回机制：多选时先取消选中，抽屉打开时先关抽屉，否则回退到上一个访问目录，根目录双击退出。
  void _handleBack() {
    if (_selectedIds.isNotEmpty) {
      setState(() => _selectedIds.clear());
      return;
    }
    final ScaffoldState? scaffoldState = _scaffoldKey.currentState;
    if (scaffoldState != null && scaffoldState.isDrawerOpen) {
      scaffoldState.closeDrawer();
      return;
    }
    if (ref.read(currentPathProvider.notifier).goBack()) {
      return;
    }
    final DateTime now = DateTime.now();
    if (_lastBackAt == null || now.difference(_lastBackAt!) > const Duration(seconds: 2)) {
      _lastBackAt = now;
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(
          const SnackBar(
            content: Text('再按一次返回退出应用'),
            duration: Duration(seconds: 2),
          ),
        );
      return;
    }
    unawaited(exitToBackground());
  }

  /// 顶栏按钮与下拉手势共用同一入口，确保目录内容和目录树同步更新。
  Future<void> _refresh() async {
    if (_selectedIds.isNotEmpty) setState(() => _selectedIds.clear());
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

  void _toggleSelect(Resource item) {
    if (item.isDir) {
      _notify('暂不支持批量下载文件夹，请进入目录选择文件');
      return;
    }
    setState(() {
      if (_selectedIds.contains(item.id)) {
        _selectedIds.remove(item.id);
      } else {
        _selectedIds.add(item.id);
      }
    });
  }

  void _toggleSelectAll(List<Resource> items) {
    final List<Resource> files = items.where((Resource e) => e.isFile).toList();
    if (files.isEmpty) return;
    setState(() {
      final bool allSelected = files.every((Resource e) => _selectedIds.contains(e.id));
      if (allSelected) {
        _selectedIds.clear();
      } else {
        _selectedIds
          ..clear()
          ..addAll(files.map((Resource e) => e.id));
      }
    });
  }

  void _clearSelection() {
    if (_selectedIds.isEmpty) return;
    setState(() => _selectedIds.clear());
  }

  /// 打开上传方式选择菜单（支持目录上传时弹出底部面板，否则直接选文件）。
  Future<void> _openUploadMenu() async {
    if (!supportsDirectoryTransfer) {
      await _pickAndUpload();
      return;
    }
    final String? action = await showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      builder: (BuildContext context) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            ListTile(
              leading: const Icon(Icons.upload_file_rounded),
              title: const Text('上传文件'),
              onTap: () => Navigator.of(context).pop('file'),
            ),
            ListTile(
              leading: const Icon(Icons.drive_folder_upload_rounded),
              title: const Text('上传文件夹'),
              onTap: () => Navigator.of(context).pop('folder'),
            ),
            const SizedBox(height: 8),
          ],
        ),
      ),
    );
    if (action == 'file') {
      await _pickAndUpload();
    } else if (action == 'folder') {
      await _pickFolderAndUpload();
    }
  }

  /// 选择批量下载的保存位置（应用私有目录或指定外部目录）。
  Future<DownloadTarget?> _askBatchTarget() {
    return showModalBottomSheet<DownloadTarget>(
      context: context,
      showDragHandle: true,
      builder: (BuildContext context) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            ListTile(
              leading: const Icon(Icons.lock_outline_rounded),
              title: const Text('保存到本地已保存'),
              subtitle: const Text('默认存放在应用私有目录，不公开，可在设置中批量导出'),
              onTap: () => Navigator.of(context).pop(DownloadTarget.defaultLocation),
            ),
            ListTile(
              leading: const Icon(Icons.drive_file_move_outline),
              title: const Text('另存为到指定目录'),
              subtitle: const Text('用系统文件选择器指定保存文件夹'),
              onTap: () => Navigator.of(context).pop(DownloadTarget.chooseLocation),
            ),
            const SizedBox(height: 8),
          ],
        ),
      ),
    );
  }

  /// 批量下载已选中的文件。
  Future<void> _batchDownload(List<Resource> items) async {
    if (_batchDownloading) return;
    final List<Resource> targets =
        items.where((Resource e) => e.isFile && _selectedIds.contains(e.id)).toList();
    if (targets.isEmpty) return;

    final ApiService api = ref.read(apiServiceProvider);
    final DownloadService service = DownloadService(api);
    DownloadTarget target = DownloadTarget.defaultLocation;
    DownloadDirectory? directory;

    if (service.offersLocationChoice) {
      final DownloadTarget? choice = await _askBatchTarget();
      if (choice == null || !mounted) return;
      target = choice;
    }

    if (target == DownloadTarget.chooseLocation) {
      try {
        directory = await pickDownloadDirectory();
      } on UnsupportedError catch (err) {
        _notify('$err');
        return;
      }
      if (directory == null || !mounted) return;
    }

    final CancelToken token = CancelToken();
    final ValueNotifier<_BatchDownloadProgress> progress =
        ValueNotifier<_BatchDownloadProgress>(
      _BatchDownloadProgress(done: 0, total: targets.length, name: targets.first.name),
    );
    setState(() => _batchDownloading = true);
    unawaited(
      showDialog<void>(
        context: context,
        barrierDismissible: false,
        builder: (BuildContext context) => _BatchDownloadDialog(
          progress: progress,
          onCancel: token.cancel,
        ),
      ),
    );

    int done = 0;
    int savedPrivateCount = 0;
    final List<String> failed = <String>[];
    bool canceled = false;

    for (final Resource resource in targets) {
      if (token.isCancelled) {
        canceled = true;
        break;
      }
      progress.value = _BatchDownloadProgress(done: done, total: targets.length, name: resource.name);
      try {
        if (directory != null) {
          await directory.saveFile(
            dio: api.dio,
            url: api.fileUrl(resource.id),
            fileName: resource.name,
            relativeDir: '',
            mime: mimeOf(resource.name),
            cancelToken: token,
          );
        } else {
          final DownloadResult result = await service.save(
            resource,
            target: DownloadTarget.defaultLocation,
          );
          if (result.savedPrivate) savedPrivateCount++;
        }
        done++;
      } on DownloadCanceledException {
        canceled = true;
        break;
      } on DioException catch (err) {
        if (CancelToken.isCancel(err)) {
          canceled = true;
          break;
        }
        failed.add(resource.name);
      } on Object {
        failed.add(resource.name);
      }
    }

    if (savedPrivateCount > 0) {
      ref.invalidate(localSavedProvider);
    }

    if (mounted && !(ModalRoute.of(context)?.isCurrent ?? true)) {
      Navigator.of(context).pop();
    }
    progress.dispose();
    if (!mounted) return;
    setState(() {
      _batchDownloading = false;
      if (!canceled) _selectedIds.clear();
    });

    if (canceled) {
      _notify('已取消，已下载 $done/${targets.length} 个文件');
    } else if (failed.isNotEmpty) {
      _notify('下载完成 $done/${targets.length} 个，失败 ${failed.length} 个：${failed.join('、')}');
    } else if (directory != null) {
      _notify('已下载 $done 个文件到 ${directory.label}');
    } else {
      _notify('已下载 $done 个文件到「本地已保存」');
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
    final String path = ref.watch(currentPathProvider);
    final int runningUploads =
        ref.watch(uploadQueueProvider).where((UploadTask task) => !task.state.isTerminal).length;

    // 仅在已登录态下因令牌过期回到登录页；访客态保留当前页并由错误视图提示登录。
    ref.listen<AsyncValue<ResourceListState>>(
      resourceListProvider,
      (AsyncValue<ResourceListState>? previous, AsyncValue<ResourceListState> next) {
        final Object? error = next.error;
        if (error is AuthExpiredException &&
            ref.read(authProvider).status == AuthStatus.signedIn) {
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

    final ColorScheme scheme = Theme.of(context).colorScheme;
    final bool signedIn = ref.watch(authProvider).status == AuthStatus.signedIn;
    final bool selecting = _selectedIds.isNotEmpty;
    final List<Resource> currentItems =
        ref.watch(resourceListProvider).value?.items ?? const <Resource>[];
    final List<Resource> currentFiles =
        currentItems.where((Resource e) => e.isFile).toList();
    final bool allSelected = currentFiles.isNotEmpty &&
        currentFiles.every((Resource e) => _selectedIds.contains(e.id));

    final Widget scaffold = Scaffold(
      key: _scaffoldKey,
      drawerEdgeDragWidth: MediaQuery.sizeOf(context).width * 0.45,
      appBar: selecting
          ? AppBar(
              backgroundColor: scheme.secondaryContainer,
              foregroundColor: scheme.onSecondaryContainer,
              leading: IconButton(
                icon: const Icon(Icons.close_rounded),
                tooltip: '取消选择',
                constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
                onPressed: _batchDownloading ? null : _clearSelection,
              ),
              title: Text(
                '已选 ${_selectedIds.length} 项',
                style: const TextStyle(
                  fontFeatures: <FontFeature>[FontFeature.tabularFigures()],
                ),
              ),
              actions: <Widget>[
                TextButton(
                  onPressed: _batchDownloading ? null : () => _toggleSelectAll(currentItems),
                  child: Text(allSelected ? '取消全选' : '全选'),
                ),
                IconButton(
                  icon: const Icon(Icons.download_rounded),
                  tooltip: '批量下载',
                  constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
                  onPressed: _batchDownloading ? null : () => _batchDownload(currentItems),
                ),
              ],
            )
          : AppBar(
              backgroundColor: scheme.surface,
              surfaceTintColor: scheme.surfaceTint,
              scrolledUnderElevation: 2,
              leading: IconButton(
                icon: const Icon(Icons.menu_rounded),
                tooltip: '目录',
                constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
                onPressed: () => _scaffoldKey.currentState?.openDrawer(),
              ),
              title: Text(pathLabel(path)),
              actions: <Widget>[
                IconButton(
                  icon: const Icon(Icons.search_rounded),
                  tooltip: '搜索',
                  constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
                  onPressed: _openSearch,
                ),
                if (runningUploads > 0) _uploadQueueButton(runningUploads),
                _moreMenu(compact: true),
              ],
            ),
      drawer: _drawer(),
      body: GestureDetector(
        behavior: HitTestBehavior.translucent,
        onHorizontalDragStart: (_) => _horizontalDragDx = 0,
        onHorizontalDragUpdate: (DragUpdateDetails details) {
          _horizontalDragDx += details.delta.dx;
        },
        onHorizontalDragEnd: (DragEndDetails details) {
          final double velocity = details.primaryVelocity ?? 0;
          final double dx = _horizontalDragDx;
          _horizontalDragDx = 0;
          if (_scaffoldKey.currentState?.isDrawerOpen ?? false) return;
          // 降低右滑呼出抽屉的距离与速度阈值（位移 > 32px 或轻快右滑且位移 > 12px），提升灵敏度。
          if (dx > 32 || (velocity > 220 && dx > 12)) {
            _scaffoldKey.currentState?.openDrawer();
          }
        },
        onHorizontalDragCancel: () => _horizontalDragDx = 0,
        child: _content(wide: false, topPadding: 10),
      ),
      floatingActionButton: signedIn && !selecting
          ? FloatingActionButton(
              tooltip: '上传',
              onPressed: _openUploadMenu,
              child: const Icon(Icons.upload_rounded),
            )
          : null,
    );

    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (bool didPop, Object? result) {
        if (didPop) return;
        _handleBack();
      },
      child: CallbackShortcuts(
        bindings: shortcuts,
        child: Focus(autofocus: true, child: scaffold),
      ),
    );
  }

  Widget _uploadQueueButton(int runningUploads) {
    return IconButton(
      tooltip: '上传队列',
      constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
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
      position: PopupMenuPosition.under,
      offset: const Offset(0, 4),
      onSelected: (String value) {
        switch (value) {
          case 'upload':
            _pickAndUpload();
            break;
          case 'upload_folder':
            _pickFolderAndUpload();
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
              subtitle: Text(widget.user?.username ?? '未登录（访客）'),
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
            Expanded(
              child: DirectoryTree(
                onSelected: () => Navigator.of(context).pop(),
                onOpenLocalSaved: _openLocalSaved,
              ),
            ),
            Divider(height: 0.5, thickness: 0.5, color: scheme.outlineVariant),
            if (ref.watch(authProvider).status == AuthStatus.signedIn)
              ListTile(
                leading: Icon(Icons.logout_rounded, color: scheme.error),
                title: Text('退出登录', style: TextStyle(color: scheme.error, fontWeight: FontWeight.w500)),
                onTap: () async {
                  Navigator.of(context).pop();
                  await ref.read(authProvider.notifier).signOut();
                },
              )
            else
              ListTile(
                leading: Icon(Icons.login_rounded, color: scheme.primary),
                title: Text('前往登录', style: TextStyle(color: scheme.primary, fontWeight: FontWeight.w500)),
                onTap: () {
                  Navigator.of(context).pop();
                  ref.read(authProvider.notifier).showLogin();
                },
              ),
          ],
        ),
      ),
    );
  }

  Widget _content({required bool wide, required double topPadding}) {
    final AsyncValue<ResourceListState> async = ref.watch(resourceListProvider);

    return RefreshIndicator(
      edgeOffset: topPadding,
      onRefresh: _refresh,
      child: async.when(
        loading: () => const Center(child: CircularProgressIndicator()),
        error: (Object error, StackTrace _) => _errorView(error, topPadding: topPadding),
        data: (ResourceListState data) => _listView(data, topPadding: topPadding),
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
                ? () => ref.read(authProvider.notifier).showLogin()
                : _refresh,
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
          if (ref.watch(authProvider).status == AuthStatus.signedIn) ...<Widget>[
            const SizedBox(height: 20),
            Center(
              child: FilledButton.tonalIcon(
                onPressed: _pickAndUpload,
                icon: const Icon(Icons.upload_file_rounded, size: 18),
                label: const Text('上传文件'),
              ),
            ),
          ],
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
                  thumbnailUrl: api.thumbnailUrl,
                  imageHeaders: headers,
                  onOpenDir: _openDir,
                  onOpenFile: _openFile,
                  selectedIds: _selectedIds,
                  onToggleSelect: _toggleSelect,
                  onLongPressItem: _toggleSelect,
                  topPadding: topPadding,
                )
              : ResourceGridView(
                  items: data.items,
                  controller: _scroll,
                  thumbnailUrl: api.thumbnailUrl,
                  imageHeaders: headers,
                  onOpenDir: _openDir,
                  onOpenFile: _openFile,
                  selectedIds: _selectedIds,
                  onToggleSelect: _toggleSelect,
                  onLongPressItem: _toggleSelect,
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

/// 批量下载进度。
class _BatchDownloadProgress {
  const _BatchDownloadProgress({
    required this.done,
    required this.total,
    required this.name,
  });

  final int done;
  final int total;
  final String name;
}

/// 批量下载进度对话框。
class _BatchDownloadDialog extends StatelessWidget {
  const _BatchDownloadDialog({required this.progress, required this.onCancel});

  final ValueNotifier<_BatchDownloadProgress> progress;
  final VoidCallback onCancel;

  @override
  Widget build(BuildContext context) {
    final ColorScheme scheme = Theme.of(context).colorScheme;
    return AlertDialog(
      title: const Text('批量下载'),
      content: ValueListenableBuilder<_BatchDownloadProgress>(
        valueListenable: progress,
        builder: (BuildContext context, _BatchDownloadProgress value, Widget? child) {
          final double? ratio = value.total <= 0 ? null : value.done / value.total;
          return Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              ClipRRect(
                borderRadius: BorderRadius.circular(999),
                child: LinearProgressIndicator(minHeight: 6, value: ratio),
              ),
              const SizedBox(height: 14),
              Text(
                '${value.done} / ${value.total} 个文件',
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
