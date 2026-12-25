import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../models/resource.dart';
import 'api_service.dart';
import 'auth_providers.dart';
import 'browser_providers.dart';
import 'providers.dart';

/// 当前搜索词，由搜索页在防抖之后写入。
class SearchQueryNotifier extends Notifier<String> {
  @override
  String build() => '';

  void setQuery(String value) {
    state = value;
  }

  void clear() {
    state = '';
  }
}

final NotifierProvider<SearchQueryNotifier, String> searchQueryProvider =
    NotifierProvider<SearchQueryNotifier, String>(SearchQueryNotifier.new);

/// 搜索结果，搜索词变化时重建。
///
/// 服务端已按 `#标签`、`:类型`、`"内容"` 语法解析，多个条件之间是 AND 关系，
/// 客户端只负责把输入原样传过去并分组展示（决策 29、30、41、68）。
class SearchResultsNotifier extends AsyncNotifier<ResourceListState> {
  static const int _pageSize = 100;

  // 每次重建都作废在途的 loadMore：搜索词变化后，旧请求的响应不得覆盖新结果。
  int _generation = 0;

  @override
  Future<ResourceListState> build() async {
    _generation++;
    // 监听登录态变化：重新登录后自动刷新搜索结果，不残留旧的 AuthExpiredException。
    ref.watch(authProvider.select((AuthState s) => '${s.status.name}:${s.user?.id ?? 0}'));
    final String query = ref.watch(searchQueryProvider).trim();
    if (query.isEmpty) {
      return const ResourceListState(items: <Resource>[]);
    }

    final ResourcePage page = await ref.read(apiServiceProvider).listResources(
          query: query,
          limit: _pageSize,
        );
    return ResourceListState(
      items: page.items,
      nextCursor: page.nextCursor,
      hasMore: page.hasMore,
      total: page.total,
    );
  }

  /// 加载更多搜索结果。
  Future<void> loadMore() async {
    final ResourceListState? current = state.value;
    if (current == null || !current.hasMore || current.nextCursor == null || current.loadingMore) {
      return;
    }

    final int generation = _generation;
    state = AsyncData<ResourceListState>(current.copyWith(loadingMore: true));
    try {
      final String query = ref.read(searchQueryProvider).trim();
      final ResourcePage page = await ref.read(apiServiceProvider).listResources(
            query: query,
            cursor: current.nextCursor,
            limit: _pageSize,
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
}

final AsyncNotifierProvider<SearchResultsNotifier, ResourceListState> searchResultsProvider =
    AsyncNotifierProvider<SearchResultsNotifier, ResourceListState>(SearchResultsNotifier.new);

/// 结果分组的展示顺序（决策 41）。
const List<String> searchGroupOrder = <String>['dir', 'image', 'video', 'text', 'pdf', 'archive', 'other'];

/// 把结果按目录与文件类别分组。
Map<String, List<Resource>> groupResults(List<Resource> items) {
  final Map<String, List<Resource>> grouped = <String, List<Resource>>{};
  for (final Resource item in items) {
    final String key = item.isDir ? 'dir' : (item.kind ?? 'other');
    grouped.putIfAbsent(key, () => <Resource>[]).add(item);
  }
  return grouped;
}
