import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../models/resource.dart';
import 'api_service.dart';
import 'auth_providers.dart';
import 'providers.dart';

/// 浏览视图：列表或网格（决策 54）。
enum BrowserViewMode { list, grid }

/// 浏览数据源：云端服务端或本地已保存。
enum BrowserSource { cloud, local }

/// 当前浏览的数据源。
class BrowserSourceNotifier extends Notifier<BrowserSource> {
  @override
  BrowserSource build() => BrowserSource.cloud;

  void select(BrowserSource next) {
    if (state == next) return;
    state = next;
  }
}

final NotifierProvider<BrowserSourceNotifier, BrowserSource> browserSourceProvider =
    NotifierProvider<BrowserSourceNotifier, BrowserSource>(BrowserSourceNotifier.new);

/// 本地虚拟目录的当前路径与访问历史栈。
class LocalCurrentPathNotifier extends Notifier<String> {
  final List<String> _history = <String>[];

  @override
  String build() => '/';

  void enter(String path) {
    final String normalized = path.isEmpty ? '/' : path;
    if (normalized == state) return;
    _history.add(state);
    state = normalized;
  }

  bool goBack() {
    if (_history.isEmpty) return false;
    state = _history.removeLast();
    return true;
  }
}

final NotifierProvider<LocalCurrentPathNotifier, String> localCurrentPathProvider =
    NotifierProvider<LocalCurrentPathNotifier, String>(LocalCurrentPathNotifier.new);

/// 排序方式：字段与升降序（决策 40）。
class SortOption {
  const SortOption(this.field, this.order);

  /// 取值 name、modified、size。
  final String field;

  /// 取值 asc、desc。
  final String order;

  bool get ascending => order == 'asc';

  SortOption toggleOrder() => SortOption(field, ascending ? 'desc' : 'asc');

  SortOption withField(String next) => SortOption(next, order);

  static const List<SortOption> presets = <SortOption>[
    SortOption('name', 'asc'),
    SortOption('modified', 'desc'),
    SortOption('size', 'desc'),
  ];
}

/// 列表数据与分页状态。
class ResourceListState {
  const ResourceListState({
    required this.items,
    this.nextCursor,
    this.hasMore = false,
    this.total = 0,
    this.loadingMore = false,
  });

  final List<Resource> items;
  final String? nextCursor;
  final bool hasMore;
  final int total;
  final bool loadingMore;

  ResourceListState copyWith({
    List<Resource>? items,
    String? nextCursor,
    bool? hasMore,
    int? total,
    bool? loadingMore,
  }) {
    return ResourceListState(
      items: items ?? this.items,
      nextCursor: nextCursor ?? this.nextCursor,
      hasMore: hasMore ?? this.hasMore,
      total: total ?? this.total,
      loadingMore: loadingMore ?? this.loadingMore,
    );
  }
}

/// 当前所在目录及浏览历史栈。
///
/// 支持单次返回回到上一个访问的目录（而不仅是父目录），并在退出登录时清空历史。
class CurrentPathNotifier extends Notifier<String> {
  final List<String> _history = <String>[];

  @override
  String build() => '/';

  bool get canGoBack => _history.isNotEmpty || state != '/';

  void enter(String path) {
    if (path == state) return;
    _history.add(state);
    // 控制历史栈上限，避免长时间浏览占用过多内存。
    if (_history.length > 100) {
      _history.removeAt(0);
    }
    state = path;
  }

  /// 返回上一个访问的目录；历史为空但不在根目录时回退到上一级。
  /// 返回 true 表示已导航，false 表示已在根目录且无历史。
  bool goBack() {
    if (_history.isNotEmpty) {
      state = _history.removeLast();
      return true;
    }
    if (state != '/') {
      state = parentOf(state);
      return true;
    }
    return false;
  }

  void pop() {
    goBack();
  }

  void reset() {
    _history.clear();
    state = '/';
  }
}

/// 返回路径的上一级，根目录返回自身。
String parentOf(String path) {
  if (path == '/' || path.isEmpty) return '/';
  final int index = path.lastIndexOf('/');
  if (index <= 0) return '/';
  return path.substring(0, index);
}

final NotifierProvider<CurrentPathNotifier, String> currentPathProvider =
    NotifierProvider<CurrentPathNotifier, String>(CurrentPathNotifier.new);

/// 当前排序方式。
class SortNotifier extends Notifier<SortOption> {
  @override
  SortOption build() => const SortOption('name', 'asc');

  void setField(String field) {
    state = state.withField(field);
  }

  void toggleOrder() {
    state = state.toggleOrder();
  }
}

final NotifierProvider<SortNotifier, SortOption> sortProvider =
    NotifierProvider<SortNotifier, SortOption>(SortNotifier.new);

/// 列表或网格。
class ViewModeNotifier extends Notifier<BrowserViewMode> {
  @override
  BrowserViewMode build() => BrowserViewMode.list;

  void toggle() {
    state = state == BrowserViewMode.list ? BrowserViewMode.grid : BrowserViewMode.list;
  }
}

final NotifierProvider<ViewModeNotifier, BrowserViewMode> viewModeProvider =
    NotifierProvider<ViewModeNotifier, BrowserViewMode>(ViewModeNotifier.new);

/// 当前目录的内容，路径、排序或登录态变化时自动重建并重新拉取。
class ResourceListNotifier extends AsyncNotifier<ResourceListState> {
  // 每次重建都作废在途的 loadMore：切换目录或排序后，旧请求的响应不得覆盖新状态。
  int _generation = 0;

  @override
  Future<ResourceListState> build() async {
    _generation++;
    // 监听登录态变化：重新登录后自动刷新，不残留旧的未登录/过期状态。
    final String authKey =
        ref.watch(authProvider.select((AuthState s) => '${s.status.name}:${s.user?.id ?? 0}'));
    if (!authKey.startsWith('${AuthStatus.signedIn.name}:')) {
      return const ResourceListState(items: <Resource>[], hasMore: false, total: 0);
    }
    final String path = ref.watch(currentPathProvider);
    final SortOption sort = ref.watch(sortProvider);

    final ResourcePage page = await ref.read(apiServiceProvider).listResources(
          path: path,
          sort: sort.field,
          order: sort.order,
        );

    return ResourceListState(
      items: page.items,
      nextCursor: page.nextCursor,
      hasMore: page.hasMore,
      total: page.total,
    );
  }

  /// 上拉加载下一页并追加到列表（决策 40）。
  Future<void> loadMore() async {
    final ResourceListState? current = state.value;
    if (current == null || !current.hasMore || current.nextCursor == null || current.loadingMore) {
      return;
    }

    final int generation = _generation;
    state = AsyncData<ResourceListState>(current.copyWith(loadingMore: true));
    try {
      final SortOption sort = ref.read(sortProvider);
      final String path = ref.read(currentPathProvider);
      final ResourcePage page = await ref.read(apiServiceProvider).listResources(
            path: path,
            sort: sort.field,
            order: sort.order,
            cursor: current.nextCursor,
          );

      if (generation != _generation) return;
      state = AsyncData<ResourceListState>(
        current.copyWith(
          items: <Resource>[...current.items, ...page.items],
          nextCursor: page.nextCursor,
          hasMore: page.hasMore,
          total: page.total,
          loadingMore: false,
        ),
      );
    } on ApiException {
      if (generation != _generation) return;
      state = AsyncData<ResourceListState>(current.copyWith(loadingMore: false));
      rethrow;
    }
  }

  /// 下拉刷新：重新从第一页加载；已有数据时保留列表，避免吞掉 RefreshIndicator 动画。
  Future<void> refresh() async {
    if (!state.hasValue) {
      state = const AsyncLoading<ResourceListState>();
    }
    state = await AsyncValue.guard<ResourceListState>(build);
  }
}

final AsyncNotifierProvider<ResourceListNotifier, ResourceListState> resourceListProvider =
    AsyncNotifierProvider<ResourceListNotifier, ResourceListState>(ResourceListNotifier.new);

/// 指定目录下的子目录，供目录树懒加载（决策 51、53）。
///
/// 当主列表已因网络断联/超时失败时，直接同步返回同一错误，避免侧栏再次长时间转圈等待。
final directoryChildrenProvider = FutureProvider.family<List<Resource>, String>((Ref ref, String path) async {
  final String authKey =
      ref.watch(authProvider.select((AuthState s) => '${s.status.name}:${s.user?.id ?? 0}'));
  if (!authKey.startsWith('${AuthStatus.signedIn.name}:')) {
    return const <Resource>[];
  }
  final ApiException? listNetworkError = ref.watch(
    resourceListProvider.select((AsyncValue<ResourceListState> s) {
      final Object? err = s.error;
      if (!s.isLoading && s.hasError && err is ApiException && err.isNetworkError) {
        return err;
      }
      return null;
    }),
  );
  if (listNetworkError != null) {
    throw listNetworkError;
  }

  final ResourcePage page = await ref.read(apiServiceProvider).listResources(
        path: path,
        sort: 'name',
        order: 'asc',
        limit: 200,
      );
  return page.items.where((Resource item) => item.isDir).toList();
});
