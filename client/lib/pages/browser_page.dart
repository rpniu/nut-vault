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
import '../services/local_saved_service.dart';
import '../services/local_saved_tree.dart';
import '../services/providers.dart';
import '../services/upload_picker.dart';
import '../services/upload_service.dart';
import '../widgets/directory_tree.dart';
import '../widgets/glass_surface.dart';
import '../widgets/resource_views.dart';
import '../widgets/tip_popup.dart';
import '../widgets/upload_panel.dart';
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
  bool _drawerTriggeredInDrag = false;
  bool _dragStartedInLeftHalf = false;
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
    if (ref.read(browserSourceProvider) != BrowserSource.cloud) return;
    if (!_scroll.hasClients) return;
    final ScrollPosition position = _scroll.position;
    if (position.pixels >= position.maxScrollExtent - 320) {
      ref.read(resourceListProvider.notifier).loadMore();
    }
  }

  void _openDir(Resource dir) {
    if (_selectedIds.isNotEmpty) setState(() => _selectedIds.clear());
    if (ref.read(browserSourceProvider) == BrowserSource.local) {
      ref.read(localCurrentPathProvider.notifier).enter(dir.path);
    } else {
      ref.read(currentPathProvider.notifier).enter(dir.path);
    }
  }

  /// 点开文件：本地与云端走同一个预览页，预览页内再按当前数据源解析来源。
  void _openFile(Resource file) {
    final List<Resource> siblings;
    if (ref.read(browserSourceProvider) == BrowserSource.local) {
      siblings = listLocalDirectoryItems(
        ref.read(localSavedProvider).value ?? const <SavedResource>[],
        ref.read(localCurrentPathProvider),
        ref.read(sortProvider),
      );
    } else {
      siblings = ref.read(resourceListProvider).value?.items ?? const <Resource>[];
    }
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => PreviewPage(
          initial: file,
          siblings: siblings,
        ),
      ),
    );
  }

  void _goUp() {
    if (_selectedIds.isNotEmpty) setState(() => _selectedIds.clear());
    if (ref.read(browserSourceProvider) == BrowserSource.local) {
      ref.read(localCurrentPathProvider.notifier).goBack();
    } else {
      ref.read(currentPathProvider.notifier).goBack();
    }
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
    final bool isLocal = ref.read(browserSourceProvider) == BrowserSource.local;
    final bool movedBack = isLocal
        ? ref.read(localCurrentPathProvider.notifier).goBack()
        : ref.read(currentPathProvider.notifier).goBack();
    if (movedBack) {
      return;
    }
    final DateTime now = DateTime.now();
    if (_lastBackAt == null || now.difference(_lastBackAt!) > const Duration(seconds: 2)) {
      _lastBackAt = now;
      showTipPopup(context, '再按一次返回退出应用', duration: const Duration(seconds: 2));
      return;
    }
    unawaited(exitToBackground());
  }

  /// 顶栏快捷键与下拉手势共用同一入口，确保目录内容和目录树同步更新。
  Future<void> _refresh({bool showFeedback = false}) async {
    if (_selectedIds.isNotEmpty) setState(() => _selectedIds.clear());
    if (ref.read(browserSourceProvider) == BrowserSource.local) {
      ref.read(confirmedEmptyDirsProvider.notifier).clearSource(BrowserSource.local);
      await ref.read(localSavedProvider.notifier).refresh();
      if (!mounted || !showFeedback) return;
      final AsyncValue<List<SavedResource>> next = ref.read(localSavedProvider);
      if (next.hasError) {
        showTipPopup(context, '刷新失败：${next.error}', isError: true);
        return;
      }
      showTipPopup(context, '已刷新', duration: const Duration(milliseconds: 1600));
      return;
    }

    await ref.read(resourceListProvider.notifier).refresh();
    final AsyncValue<ResourceListState> next = ref.read(resourceListProvider);
    if (!next.hasError) {
      // 主列表刷新成功后再刷新侧栏目录树，避免断网时同时发起多路超时请求。
      ref.read(confirmedEmptyDirsProvider.notifier).clearSource(BrowserSource.cloud);
      ref.invalidate(directoryChildrenProvider);
    }
    if (!mounted || !showFeedback) return;

    if (next.hasError) {
      final Object error = next.error!;
      if (error is AuthExpiredException) return;
      final String message = error is ApiException ? error.message : '$error';
      showTipPopup(context, '刷新失败：$message', isError: true);
      return;
    }
    showTipPopup(context, '已刷新', duration: const Duration(milliseconds: 1600));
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
      showTipPopup(context, '已跳过无法读取大小或为空的文件：${resolved.skipped.join('、')}');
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
    setState(() {
      if (_selectedIds.contains(item.id)) {
        _selectedIds.remove(item.id);
      } else {
        _selectedIds.add(item.id);
      }
    });
  }

  void _toggleSelectAll(List<Resource> items) {
    if (items.isEmpty) return;
    setState(() {
      final bool allSelected = items.every((Resource e) => _selectedIds.contains(e.id));
      if (allSelected) {
        _selectedIds.clear();
      } else {
        _selectedIds
          ..clear()
          ..addAll(items.map((Resource e) => e.id));
      }
    });
  }

  void _clearSelection() {
    if (_selectedIds.isEmpty) return;
    setState(() => _selectedIds.clear());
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

  /// 批量下载已选中的文件与文件夹（文件夹递归展开，写入指定目录时保留子目录结构）。
  Future<void> _batchDownload(List<Resource> items) async {
    if (_batchDownloading) return;
    final List<Resource> selected =
        items.where((Resource e) => _selectedIds.contains(e.id)).toList();
    if (selected.isEmpty) return;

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

    final bool hasDir = selected.any((Resource e) => e.isDir);
    final CancelToken token = CancelToken();
    final ValueNotifier<_BatchDownloadProgress> progress =
        ValueNotifier<_BatchDownloadProgress>(
      hasDir
          ? const _BatchDownloadProgress(done: 0, total: 0, name: '正在统计待下载文件…')
          : _BatchDownloadProgress(done: 0, total: selected.length, name: selected.first.name),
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

    final List<RemoteFile> files = <RemoteFile>[];
    final List<String> failed = <String>[];
    bool canceled = false;

    for (final Resource item in selected) {
      if (token.isCancelled) {
        canceled = true;
        break;
      }
      if (item.isFile) {
        files.add(RemoteFile(item, ''));
        continue;
      }
      progress.value = _BatchDownloadProgress(done: 0, total: 0, name: '正在扫描 ${item.name}/');
      try {
        files.addAll(await collectRemoteFiles(api, item));
      } on AuthExpiredException {
        if (mounted && !(ModalRoute.of(context)?.isCurrent ?? true)) {
          Navigator.of(context).pop();
        }
        progress.dispose();
        if (mounted) {
          setState(() => _batchDownloading = false);
          ref.read(authProvider.notifier).expired();
        }
        return;
      } on Object {
        failed.add('${item.name}/');
      }
    }

    if (!canceled && files.isEmpty) {
      if (mounted && !(ModalRoute.of(context)?.isCurrent ?? true)) {
        Navigator.of(context).pop();
      }
      progress.dispose();
      if (!mounted) return;
      setState(() {
        _batchDownloading = false;
        _selectedIds.clear();
      });
      _notify(
        failed.isNotEmpty
            ? '文件夹读取失败：${failed.join('、')}'
            : '所选文件夹内没有可下载的文件',
      );
      return;
    }

    int done = 0;
    int savedPrivateCount = 0;

    for (final RemoteFile entry in files) {
      if (token.isCancelled) {
        canceled = true;
        break;
      }
      final Resource resource = entry.resource;
      progress.value = _BatchDownloadProgress(done: done, total: files.length, name: resource.name);
      try {
        if (directory != null) {
          await directory.saveFile(
            dio: api.dio,
            url: api.fileUrl(resource.id),
            fileName: resource.name,
            relativeDir: entry.relativeDir,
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
      _notify('已取消，已下载 $done/${files.length} 个文件');
    } else if (failed.isNotEmpty) {
      _notify('下载完成 $done/${files.length} 个，失败 ${failed.length} 个：${failed.join('、')}');
    } else if (directory != null) {
      _notify('已下载 $done 个文件到 ${directory.label}');
    } else {
      _notify('已下载 $done 个文件到「本地已保存」');
    }
  }

  /// 批量导出选中的本地文件与文件夹（保留子目录结构）。
  Future<void> _batchExportLocal(List<Resource> items) async {
    if (_batchDownloading) return;
    final List<Resource> selected =
        items.where((Resource e) => _selectedIds.contains(e.id)).toList();
    if (selected.isEmpty) return;

    final List<SavedResource> allSaved =
        ref.read(localSavedProvider).value ?? const <SavedResource>[];
    final ({List<SavedResource> files, Map<String, String> relativeDirs}) expanded =
        expandLocalSelection(allSaved, selected);
    if (expanded.files.isEmpty) {
      _notify('所选文件夹内没有可导出的文件');
      return;
    }

    setState(() => _batchDownloading = true);
    try {
      final BatchExportResult result = await ref.read(localSavedServiceProvider).exportBatch(
            expanded.files,
            relativeDirs: expanded.relativeDirs,
          );
      if (!mounted || result.canceled) return;
      setState(() => _selectedIds.clear());
      if (result.failed.isNotEmpty) {
        _notify('已导出 ${result.exported}/${result.total} 个，失败：${result.failed.join('、')}');
      } else {
        _notify('已导出 ${result.exported} 个文件到 ${result.destination ?? '所选目录'}');
      }
    } on Object catch (err) {
      if (mounted) _notify('批量导出失败：$err');
    } finally {
      if (mounted) setState(() => _batchDownloading = false);
    }
  }

  /// 批量删除选中的本地文件与文件夹（递归删除文件夹内的本地副本）。
  Future<void> _batchDeleteLocal(List<Resource> items) async {
    if (_batchDownloading) return;
    final List<Resource> selected =
        items.where((Resource e) => _selectedIds.contains(e.id)).toList();
    if (selected.isEmpty) return;

    final List<SavedResource> allSaved =
        ref.read(localSavedProvider).value ?? const <SavedResource>[];
    final ({List<SavedResource> files, Map<String, String> relativeDirs}) expanded =
        expandLocalSelection(allSaved, selected);
    if (expanded.files.isEmpty) {
      setState(() => _selectedIds.clear());
      return;
    }

    final int count = expanded.files.length;
    final bool? confirmed = await showDialog<bool>(
      context: context,
      builder: (BuildContext context) => AlertDialog(
        title: const Text('删除本地副本'),
        content: Text('确定删除选中的 $count 个本地已保存文件？这不会影响服务端原文件。'),
        actions: <Widget>[
          TextButton(onPressed: () => Navigator.of(context).pop(false), child: const Text('取消')),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: Theme.of(context).colorScheme.error),
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('删除'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;

    setState(() => _batchDownloading = true);
    try {
      await ref
          .read(localSavedProvider.notifier)
          .deleteIds(expanded.files.map((SavedResource e) => e.id).toList());
      if (!mounted) return;
      setState(() => _selectedIds.clear());
      _notify('已删除 $count 个本地副本');
    } on Object catch (err) {
      if (mounted) _notify('删除失败：$err');
    } finally {
      if (mounted) setState(() => _batchDownloading = false);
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

  void _notify(String message) {
    if (!mounted) return;
    showTipPopup(context, message);
  }

  @override
  Widget build(BuildContext context) {
    final BrowserSource source = ref.watch(browserSourceProvider);
    final bool isLocal = source == BrowserSource.local;
    final String cloudPath = ref.watch(currentPathProvider);
    final String localPath = ref.watch(localCurrentPathProvider);
    final String activePath = isLocal ? localPath : cloudPath;
    final SortOption sort = ref.watch(sortProvider);
    final int runningUploads =
        ref.watch(uploadQueueProvider).where((UploadTask task) => !task.state.isTerminal).length;

    // 切换数据源时自动清空多选并回到顶部。
    ref.listen<BrowserSource>(browserSourceProvider, (BrowserSource? previous, BrowserSource next) {
      if (previous != next) {
        if (_selectedIds.isNotEmpty) setState(() => _selectedIds.clear());
        if (_scroll.hasClients) _scroll.jumpTo(0);
      }
    });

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
      if (!isLocal) ...<ShortcutActivator, VoidCallback>{
        const SingleActivator(LogicalKeyboardKey.keyF, control: true): _openSearch,
        const SingleActivator(LogicalKeyboardKey.keyF, meta: true): _openSearch,
      },
      const SingleActivator(LogicalKeyboardKey.f5): _refresh,
      const SingleActivator(LogicalKeyboardKey.keyR, control: true): _refresh,
      const SingleActivator(LogicalKeyboardKey.keyR, meta: true): _refresh,
      if (activePath != '/') ...<ShortcutActivator, VoidCallback>{
        const SingleActivator(LogicalKeyboardKey.arrowUp, alt: true): _goUp,
        const SingleActivator(LogicalKeyboardKey.arrowUp, meta: true): _goUp,
      },
    };

    final ColorScheme scheme = Theme.of(context).colorScheme;
    final bool signedIn = ref.watch(authProvider).status == AuthStatus.signedIn;
    final bool selecting = _selectedIds.isNotEmpty;
    final List<Resource> currentItems = isLocal
        ? listLocalDirectoryItems(
            ref.watch(localSavedProvider).value ?? const <SavedResource>[],
            localPath,
            sort,
          )
        : (ref.watch(resourceListProvider).value?.items ?? const <Resource>[]);
    final bool allSelected = currentItems.isNotEmpty &&
        currentItems.every((Resource e) => _selectedIds.contains(e.id));

    final String titleText = isLocal
        ? (localPath == '/' ? '本地' : pathLabel(localPath))
        : pathLabel(cloudPath);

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
                if (isLocal) ...<Widget>[
                  IconButton(
                    icon: const Icon(Icons.download_rounded),
                    tooltip: '导出',
                    constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
                    onPressed: _batchDownloading ? null : () => _batchExportLocal(currentItems),
                  ),
                  IconButton(
                    icon: Icon(Icons.delete_outline_rounded, color: scheme.error),
                    tooltip: '删除',
                    constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
                    onPressed: _batchDownloading ? null : () => _batchDeleteLocal(currentItems),
                  ),
                ] else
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
              title: Row(
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  if (activePath == '/') ...<Widget>[
                    Text(
                      '/',
                      style: TextStyle(
                        color: scheme.onSurfaceVariant,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                    const SizedBox(width: 6),
                  ],
                  Flexible(
                    child: Text(
                      titleText,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                ],
              ),
              actions: <Widget>[
                if (!isLocal)
                  IconButton(
                    icon: const Icon(Icons.search_rounded),
                    tooltip: '搜索',
                    constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
                    onPressed: _openSearch,
                  ),
                if (!isLocal && runningUploads > 0) _uploadQueueButton(runningUploads),
                _moreMenu(signedIn: signedIn && !isLocal),
              ],
            ),
      drawer: _drawer(),
      body: GestureDetector(
        behavior: HitTestBehavior.translucent,
        onHorizontalDragStart: (DragStartDetails details) {
          _horizontalDragDx = 0;
          _drawerTriggeredInDrag = false;
          _dragStartedInLeftHalf =
              details.globalPosition.dx <= MediaQuery.sizeOf(context).width * 0.5;
        },
        onHorizontalDragUpdate: (DragUpdateDetails details) {
          if (!_dragStartedInLeftHalf) return;
          _horizontalDragDx += details.delta.dx;
          if (_drawerTriggeredInDrag) return;
          if (_scaffoldKey.currentState?.isDrawerOpen ?? false) return;
          if (_horizontalDragDx > 16) {
            _drawerTriggeredInDrag = true;
            _scaffoldKey.currentState?.openDrawer();
          }
        },
        onHorizontalDragEnd: (DragEndDetails details) {
          final double velocity = details.primaryVelocity ?? 0;
          final double dx = _horizontalDragDx;
          final bool alreadyTriggered = _drawerTriggeredInDrag;
          final bool startedInLeftHalf = _dragStartedInLeftHalf;
          _horizontalDragDx = 0;
          _drawerTriggeredInDrag = false;
          _dragStartedInLeftHalf = false;
          if (alreadyTriggered || !startedInLeftHalf) return;
          if (_scaffoldKey.currentState?.isDrawerOpen ?? false) return;
          // 仅从左半屏起始的右滑呼出抽屉（滑动 > 16px 即触发，或轻快右滑且位移 > 6px）。
          if (dx > 16 || (velocity > 150 && dx > 6)) {
            _scaffoldKey.currentState?.openDrawer();
          }
        },
        onHorizontalDragCancel: () {
          _horizontalDragDx = 0;
          _drawerTriggeredInDrag = false;
          _dragStartedInLeftHalf = false;
        },
        child: _content(
          async: isLocal
              ? ref.watch(localSavedProvider).whenData((List<SavedResource> savedItems) {
                  final List<Resource> items = listLocalDirectoryItems(savedItems, localPath, sort);
                  return ResourceListState(items: items, hasMore: false, total: items.length);
                })
              : ref.watch(resourceListProvider),
          isLocal: isLocal,
          topPadding: 10,
        ),
      ),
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

  /// 收纳上传、视图、排序与设置至“更多”菜单，保持页面清爽无悬浮按钮遮挡。
  Widget _moreMenu({required bool signedIn}) {
    return PopupMenuButton<String>(
      tooltip: '更多操作',
      icon: const Icon(Icons.more_horiz_rounded, size: 20),
      position: PopupMenuPosition.under,
      offset: const Offset(0, 4),
      constraints: const BoxConstraints(minWidth: 188),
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
      itemBuilder: (BuildContext context) {
        final BrowserViewMode viewMode = ref.read(viewModeProvider);
        final SortOption sort = ref.read(sortProvider);
        final IconData orderIcon =
            sort.ascending ? Icons.arrow_upward_rounded : Icons.arrow_downward_rounded;

        return <PopupMenuEntry<String>>[
          if (signedIn) ...<PopupMenuEntry<String>>[
            const PopupMenuItem<String>(
              value: 'upload',
              child: _MenuEntry(icon: Icons.upload_file_rounded, label: '上传文件'),
            ),
            if (supportsDirectoryTransfer)
              const PopupMenuItem<String>(
                value: 'upload_folder',
                child: _MenuEntry(icon: Icons.drive_folder_upload_rounded, label: '上传文件夹'),
              ),
            const PopupMenuDivider(height: 9),
          ],
          PopupMenuItem<String>(
            value: 'toggle_view',
            child: _MenuEntry(
              icon: viewMode == BrowserViewMode.list ? Icons.grid_view_rounded : Icons.view_list_rounded,
              label: viewMode == BrowserViewMode.list ? '网格视图' : '列表视图',
            ),
          ),
          const PopupMenuDivider(height: 9),
          PopupMenuItem<String>(
            value: 'sort_name',
            child: _MenuEntry(
              icon: Icons.sort_by_alpha_rounded,
              label: '按名称排序',
              selected: sort.field == 'name',
              trailingIcon: sort.field == 'name' ? orderIcon : null,
            ),
          ),
          PopupMenuItem<String>(
            value: 'sort_modified',
            child: _MenuEntry(
              icon: Icons.schedule_rounded,
              label: '按修改时间排序',
              selected: sort.field == 'modified',
              trailingIcon: sort.field == 'modified' ? orderIcon : null,
            ),
          ),
          PopupMenuItem<String>(
            value: 'sort_size',
            child: _MenuEntry(
              icon: Icons.data_usage_rounded,
              label: '按大小排序',
              selected: sort.field == 'size',
              trailingIcon: sort.field == 'size' ? orderIcon : null,
            ),
          ),
          const PopupMenuDivider(height: 9),
          const PopupMenuItem<String>(
            value: 'settings',
            child: _MenuEntry(icon: Icons.settings_outlined, label: '设置'),
          ),
        ];
      },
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
              title: Text('NutVault', style: Theme.of(context).textTheme.titleMedium),
              subtitle: Text(widget.user?.username ?? '未登录（访客）'),
            ),
            Divider(height: 0.8, thickness: 0.8, color: scheme.outlineVariant),
            Expanded(
              child: DirectoryTree(
                onSelected: () => Navigator.of(context).pop(),
              ),
            ),
            Divider(height: 0.5, thickness: 0.5, color: scheme.outlineVariant),
            Row(
              children: <Widget>[
                Expanded(
                  child: ref.watch(authProvider).status == AuthStatus.signedIn
                      ? ListTile(
                          leading: Icon(Icons.logout_rounded, color: scheme.error),
                          title: Text(
                            '退出登录',
                            style: TextStyle(color: scheme.error, fontWeight: FontWeight.w500),
                          ),
                          onTap: () async {
                            Navigator.of(context).pop();
                            await ref.read(authProvider.notifier).signOut();
                          },
                        )
                      : ListTile(
                          leading: Icon(Icons.login_rounded, color: scheme.primary),
                          title: Text(
                            '前往登录',
                            style: TextStyle(color: scheme.primary, fontWeight: FontWeight.w500),
                          ),
                          onTap: () {
                            Navigator.of(context).pop();
                            ref.read(authProvider.notifier).showLogin();
                          },
                        ),
                ),
                Padding(
                  padding: const EdgeInsets.only(right: 6),
                  child: IconButton(
                    icon: const Icon(Icons.settings_outlined),
                    tooltip: '设置',
                    constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
                    onPressed: () {
                      Navigator.of(context).pop();
                      _openSettings();
                    },
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _content({
    required AsyncValue<ResourceListState> async,
    required bool isLocal,
    required double topPadding,
  }) {
    final bool signedIn = ref.watch(authProvider).status == AuthStatus.signedIn;
    if (!isLocal && !signedIn) {
      return _signedOutView(topPadding: topPadding);
    }
    return RefreshIndicator(
      edgeOffset: topPadding,
      onRefresh: () => _refresh(showFeedback: true),
      child: async.when(
        skipLoadingOnRefresh: true,
        loading: () => const Center(child: CircularProgressIndicator()),
        error: (Object error, StackTrace _) => _errorView(error, topPadding: topPadding),
        data: (ResourceListState data) => _listView(
          data,
          topPadding: topPadding,
          isLocal: isLocal,
        ),
      ),
    );
  }

  Widget _signedOutView({required double topPadding}) {
    final ColorScheme scheme = Theme.of(context).colorScheme;
    return ListView(
      physics: const AlwaysScrollableScrollPhysics(),
      padding: EdgeInsets.fromLTRB(24, topPadding + 16, 24, 24),
      children: <Widget>[
        const SizedBox(height: 90),
        Center(
          child: SquircleIconBadge(
            icon: Icons.person_off_outlined,
            color: scheme.primary,
            size: 68,
            iconSize: 32,
          ),
        ),
        const SizedBox(height: 16),
        Text(
          '未登录',
          textAlign: TextAlign.center,
          style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600, color: scheme.onSurface),
        ),
        const SizedBox(height: 6),
        Text(
          '登录后可浏览和管理云端文件；也可在左侧切换到「本地」查看已保存内容',
          textAlign: TextAlign.center,
          style: TextStyle(fontSize: 13.5, color: scheme.onSurfaceVariant),
        ),
        const SizedBox(height: 20),
        Center(
          child: FilledButton.icon(
            onPressed: () => ref.read(authProvider.notifier).showLogin(),
            icon: const Icon(Icons.login_rounded, size: 18),
            label: const Text('前往登录'),
          ),
        ),
      ],
    );
  }

  Widget _errorView(Object error, {required double topPadding}) {
    final String message = error is ApiException ? error.message : '$error';
    final bool expired = error is AuthExpiredException;
    final ColorScheme scheme = Theme.of(context).colorScheme;

    return ListView(
      physics: const AlwaysScrollableScrollPhysics(),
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

  Widget _listView(
    ResourceListState data, {
    required double topPadding,
    bool isLocal = false,
  }) {
    final ColorScheme scheme = Theme.of(context).colorScheme;
    if (data.items.isEmpty) {
      return ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: EdgeInsets.fromLTRB(24, topPadding + 16, 24, 24),
        children: <Widget>[
          const SizedBox(height: 90),
          Center(
            child: SquircleIconBadge(
              icon: isLocal ? Icons.lock_outline_rounded : Icons.folder_open_rounded,
              color: isLocal ? context.vaultColors.archiveTint : scheme.primary,
              size: 68,
              iconSize: 34,
            ),
          ),
          const SizedBox(height: 16),
          Text(
            isLocal ? '暂无本地文件' : '该目录为空',
            textAlign: TextAlign.center,
            style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600, color: scheme.onSurface),
          ),
          const SizedBox(height: 6),
          Text(
            isLocal ? '在云端保存或下载的资源会按目录结构展示在这里' : '当前目录还没有文件或子文件夹',
            textAlign: TextAlign.center,
            style: TextStyle(fontSize: 13.5, color: scheme.onSurfaceVariant),
          ),
          if (!isLocal && ref.watch(authProvider).status == AuthStatus.signedIn) ...<Widget>[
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
                  thumbnailUrl: isLocal ? null : api.thumbnailUrl,
                  imageHeaders: isLocal ? const <String, String>{} : headers,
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
                  thumbnailUrl: isLocal ? null : api.thumbnailUrl,
                  imageHeaders: isLocal ? const <String, String>{} : headers,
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
  const _MenuEntry({
    required this.icon,
    required this.label,
    this.selected = false,
    this.trailingIcon,
  });

  final IconData icon;
  final String label;
  final bool selected;
  final IconData? trailingIcon;

  @override
  Widget build(BuildContext context) {
    final ColorScheme scheme = Theme.of(context).colorScheme;
    final Color iconColor = selected ? scheme.primary : scheme.onSurfaceVariant;
    final TextStyle labelStyle = TextStyle(
      color: selected ? scheme.primary : scheme.onSurface,
      fontWeight: selected ? FontWeight.w600 : FontWeight.w400,
    );

    return Row(
      children: <Widget>[
        Icon(icon, size: 18, color: iconColor),
        const SizedBox(width: 10),
        Expanded(child: Text(label, style: labelStyle)),
        if (trailingIcon != null) ...<Widget>[
          const SizedBox(width: 8),
          Icon(trailingIcon, size: 15, color: scheme.primary),
        ],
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
                value.total <= 0 ? '正在准备下载…' : '${value.done} / ${value.total} 个文件',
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
