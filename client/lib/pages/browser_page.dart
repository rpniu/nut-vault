import 'package:file_picker/file_picker.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../format/display.dart';
import '../models/resource.dart';
import '../models/upload_task.dart';
import '../services/api_service.dart';
import '../services/auth_providers.dart';
import '../services/browser_providers.dart';
import '../services/providers.dart';
import '../services/upload_picker.dart';
import '../services/upload_service.dart';
import '../widgets/directory_tree.dart';
import '../widgets/resource_views.dart';
import '../widgets/upload_panel.dart';
import 'preview_page.dart';
import 'search_page.dart';
import 'settings_page.dart';

/// 浏览页：左侧目录树与右侧内容区，窄屏改为抽屉（决策 51、53）。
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

  @override
  Widget build(BuildContext context) {
    final bool wide = MediaQuery.sizeOf(context).width >= 900;
    final String path = ref.watch(currentPathProvider);
    final int runningUploads =
        ref.watch(uploadQueueProvider).where((task) => !task.state.isTerminal).length;

    // 登录过期时回到登录页。
    ref.listen<AsyncValue<ResourceListState>>(resourceListProvider, (AsyncValue<ResourceListState>? previous, AsyncValue<ResourceListState> next) {
      final Object? error = next.error;
      if (error is AuthExpiredException) {
        ref.read(authProvider.notifier).expired();
      }
    });

    return Scaffold(
      appBar: AppBar(
        leading: wide
            ? null
            : Builder(
                builder: (BuildContext context) => IconButton(
                  icon: const Icon(Icons.menu),
                  tooltip: '目录',
                  onPressed: () => Scaffold.of(context).openDrawer(),
                ),
              ),
        title: Text(wide ? 'NutVault' : pathLabel(path)),
        actions: <Widget>[
          if (!wide && path != '/')
            IconButton(icon: const Icon(Icons.arrow_upward), tooltip: '上一级', onPressed: _goUp),
          IconButton(
            icon: const Icon(Icons.refresh),
            tooltip: '刷新',
            onPressed: _refresh,
          ),
          IconButton(
            icon: const Icon(Icons.upload_file),
            tooltip: '上传',
            onPressed: _pickAndUpload,
          ),
          if (runningUploads > 0)
            IconButton(
              tooltip: '上传队列',
              onPressed: _openUploadPanel,
              icon: Badge(
                label: Text('$runningUploads'),
                child: const Icon(Icons.cloud_upload_outlined),
              ),
            ),
          IconButton(
            icon: const Icon(Icons.search),
            tooltip: '搜索',
            onPressed: () => Navigator.of(context).push(
              MaterialPageRoute<void>(builder: (_) => const SearchPage()),
            ),
          ),
          _sortButton(),
          IconButton(
            icon: Icon(ref.watch(viewModeProvider) == BrowserViewMode.list ? Icons.grid_view : Icons.view_list),
            tooltip: '切换视图',
            onPressed: () => ref.read(viewModeProvider.notifier).toggle(),
          ),
          IconButton(
            icon: const Icon(Icons.settings_outlined),
            tooltip: '设置',
            onPressed: () => Navigator.of(context).push(
              MaterialPageRoute<void>(builder: (_) => const SettingsPage()),
            ),
          ),
        ],
      ),
      drawer: wide ? null : _drawer(),
      body: Row(
        children: <Widget>[
          if (wide) ...<Widget>[
            SizedBox(width: 260, child: DirectoryTree()),
            const VerticalDivider(width: 1),
          ],
          Expanded(child: _content(wide)),
        ],
      ),
    );
  }

  Widget _drawer() {
    return Drawer(
      child: SafeArea(
        child: Column(
          children: <Widget>[
            ListTile(
              title: Text('NutVault', style: Theme.of(context).textTheme.titleMedium),
              subtitle: Text(widget.user?.username ?? ''),
              trailing: IconButton(
                icon: const Icon(Icons.settings_outlined),
                tooltip: '设置',
                onPressed: () {
                  Navigator.of(context).pop();
                  Navigator.of(context).push(
                    MaterialPageRoute<void>(builder: (_) => const SettingsPage()),
                  );
                },
              ),
            ),
            const Divider(height: 1),
            Expanded(
              child: DirectoryTree(onSelected: () => Navigator.of(context).pop()),
            ),
            const Divider(height: 1),
            ListTile(
              leading: const Icon(Icons.logout),
              title: const Text('退出登录'),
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

  Widget _content(bool wide) {
    final AsyncValue<ResourceListState> async = ref.watch(resourceListProvider);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        if (wide)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
            child: BreadcrumbsBar(),
          ),
        Expanded(
          child: RefreshIndicator(
            onRefresh: _refresh,
            child: async.when(
              loading: () => const Center(child: CircularProgressIndicator()),
              error: (Object error, StackTrace _) => _errorView(error),
              data: (ResourceListState data) => _listView(data),
            ),
          ),
        ),
      ],
    );
  }

  Widget _errorView(Object error) {
    final String message = error is ApiException ? error.message : '$error';
    final bool expired = error is AuthExpiredException;

    return ListView(
      padding: const EdgeInsets.all(24),
      children: <Widget>[
        const SizedBox(height: 60),
        Icon(Icons.cloud_off, size: 48, color: Theme.of(context).colorScheme.onSurfaceVariant),
        const SizedBox(height: 12),
        Text(message, textAlign: TextAlign.center),
        const SizedBox(height: 16),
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

  Widget _listView(ResourceListState data) {
    if (data.items.isEmpty) {
      return ListView(
        padding: const EdgeInsets.all(24),
        children: <Widget>[
          const SizedBox(height: 60),
          Icon(Icons.folder_open_outlined, size: 48, color: Theme.of(context).colorScheme.onSurfaceVariant),
          const SizedBox(height: 12),
          Text('该目录为空', textAlign: TextAlign.center, style: TextStyle(color: Theme.of(context).colorScheme.onSurfaceVariant)),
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
                )
              : ResourceGridView(
                  items: data.items,
                  controller: _scroll,
                  thumbnailUrl: api.thumbnailUrl,
                  imageHeaders: headers,
                  onOpenDir: _openDir,
                  onOpenFile: _openFile,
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
              style: TextStyle(fontSize: 12, color: Theme.of(context).colorScheme.onSurfaceVariant),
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
      icon: const Icon(Icons.sort),
      onSelected: (String field) {
        final SortNotifier notifier = ref.read(sortProvider.notifier);
        if (sort.field == field) {
          notifier.toggleOrder();
        } else {
          notifier.setField(field);
        }
      },
      itemBuilder: (BuildContext context) => <PopupMenuEntry<String>>[
        _sortItem('name', '名称', sort),
        _sortItem('modified', '修改时间', sort),
        _sortItem('size', '大小', sort),
      ],
    );
  }

  PopupMenuItem<String> _sortItem(String field, String label, SortOption sort) {
    final bool active = sort.field == field;
    return PopupMenuItem<String>(
      value: field,
      child: Row(
        children: <Widget>[
          Expanded(child: Text(label)),
          if (active)
            Icon(sort.ascending ? Icons.arrow_upward : Icons.arrow_downward, size: 16),
        ],
      ),
    );
  }
}
