import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../format/display.dart';
import '../models/resource.dart';
import '../services/api_service.dart';
import '../services/browser_providers.dart';
import '../services/search_providers.dart';

/// 搜索页：防抖实时搜索、语法提示与按类型分组（决策 41、68）。
class SearchPage extends ConsumerStatefulWidget {
  const SearchPage({super.key});

  @override
  ConsumerState<SearchPage> createState() => _SearchPageState();
}

class _SearchPageState extends ConsumerState<SearchPage> {
  final TextEditingController _controller = TextEditingController();
  final ScrollController _scroll = ScrollController();
  Timer? _debounce;

  static const List<String> _syntaxTips = <String>['#标签', ':图片', ':视频', ':文本', ':PDF', ':压缩包', '"内容"'];

  @override
  void initState() {
    super.initState();
    _scroll.addListener(_maybeLoadMore);
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _controller.dispose();
    _scroll.removeListener(_maybeLoadMore);
    _scroll.dispose();
    super.dispose();
  }

  void _maybeLoadMore() {
    if (!_scroll.hasClients) return;
    final ScrollPosition position = _scroll.position;
    if (position.pixels >= position.maxScrollExtent - 240) {
      ref.read(searchResultsProvider.notifier).loadMore();
    }
  }

  /// 输入停止 300ms 后才发起请求（决策 68）。
  void _onChanged(String value) {
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 300), () {
      ref.read(searchQueryProvider.notifier).setQuery(value);
    });
  }

  /// 点击语法提示：把符号插入输入框并触发搜索。
  void _insertTip(String tip) {
    final String current = _controller.text;
    final String next = current.isEmpty ? tip : '$current $tip';
    _controller.text = next;
    _controller.selection = TextSelection.collapsed(offset: next.length);
    _debounce?.cancel();
    ref.read(searchQueryProvider.notifier).setQuery(next);
  }

  void _clear() {
    _controller.clear();
    _debounce?.cancel();
    ref.read(searchQueryProvider.notifier).clear();
  }

  void _openDir(Resource dir) {
    ref.read(currentPathProvider.notifier).enter(dir.path);
    Navigator.of(context).pop();
  }

  void _openFile(Resource file) {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text('预览将在后续接入：${file.name}'), duration: const Duration(seconds: 2)),
    );
  }

  @override
  Widget build(BuildContext context) {
    final AsyncValue<ResourceListState> async = ref.watch(searchResultsProvider);
    final String query = ref.watch(searchQueryProvider).trim();

    return Scaffold(
      appBar: AppBar(
        title: TextField(
          controller: _controller,
          autofocus: true,
          textInputAction: TextInputAction.search,
          decoration: InputDecoration(
            hintText: '搜索：名称 / #标签 / :类型 / "内容"',
            border: InputBorder.none,
            suffixIcon: _controller.text.isEmpty
                ? null
                : IconButton(icon: const Icon(Icons.clear), tooltip: '清除', onPressed: _clear),
          ),
          onChanged: (String value) {
            setState(() {}); // 更新清除按钮的显示。
            _onChanged(value);
          },
        ),
      ),
      body: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          SizedBox(
            height: 44,
            child: ListView.separated(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.symmetric(horizontal: 12),
              itemCount: _syntaxTips.length,
              separatorBuilder: (BuildContext context, int index) => const SizedBox(width: 8),
              itemBuilder: (BuildContext context, int index) {
                final String tip = _syntaxTips[index];
                return ActionChip(
                  label: Text(tip),
                  onPressed: () => _insertTip(tip),
                );
              },
            ),
          ),
          const Divider(height: 1),
          Expanded(
            child: query.isEmpty
                ? _emptyHint()
                : async.when(
                    loading: () => const Center(child: CircularProgressIndicator()),
                    error: (Object error, StackTrace _) => _errorView(error),
                    data: (ResourceListState data) => _results(data),
                  ),
          ),
        ],
      ),
    );
  }

  Widget _emptyHint() {
    return ListView(
      padding: const EdgeInsets.all(24),
      children: <Widget>[
        const SizedBox(height: 60),
        Icon(Icons.search, size: 48, color: Theme.of(context).colorScheme.onSurfaceVariant),
        const SizedBox(height: 12),
        Text(
          '输入关键词开始搜索\n'
          '可用语法：#标签 按标签、:图片 按类型、"内容" 搜正文\n'
          '多个条件之间是 AND 关系',
          textAlign: TextAlign.center,
          style: TextStyle(color: Theme.of(context).colorScheme.onSurfaceVariant, height: 1.8),
        ),
      ],
    );
  }

  Widget _errorView(Object error) {
    final bool expired = error is AuthExpiredException;
    final String message = error is ApiException ? error.message : '$error';

    return ListView(
      padding: const EdgeInsets.all(24),
      children: <Widget>[
        const SizedBox(height: 60),
        Text(message, textAlign: TextAlign.center),
        const SizedBox(height: 16),
        Center(
          child: FilledButton(
            onPressed: expired
                ? () => Navigator.of(context).pop()
                : () => ref.invalidate(searchResultsProvider),
            child: Text(expired ? '返回' : '重试'),
          ),
        ),
      ],
    );
  }

  Widget _results(ResourceListState data) {
    if (data.items.isEmpty) {
      return ListView(
        padding: const EdgeInsets.all(24),
        children: <Widget>[
          const SizedBox(height: 60),
          Text('没有匹配的资源', textAlign: TextAlign.center, style: TextStyle(color: Theme.of(context).colorScheme.onSurfaceVariant)),
        ],
      );
    }

    final Map<String, List<Resource>> grouped = groupResults(data.items);
    final List<String> keys = searchGroupOrder.where((String key) => grouped.containsKey(key)).toList();

    return ListView(
      controller: _scroll,
      children: <Widget>[
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
          child: Text('共 ${data.total} 项', style: TextStyle(fontSize: 12, color: Theme.of(context).colorScheme.onSurfaceVariant)),
        ),
        for (final String key in keys) ...<Widget>[
          _groupHeader(key, grouped[key]!.length),
          ...grouped[key]!.map((Resource item) => _resultTile(item)),
        ],
        if (data.loadingMore)
          const Padding(
            padding: EdgeInsets.symmetric(vertical: 12),
            child: Center(child: SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2))),
          ),
      ],
    );
  }

  Widget _groupHeader(String key, int count) {
    final String label = key == 'dir' ? '目录' : kindLabel(key);
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 6),
      child: Text(
        '$label（$count）',
        style: Theme.of(context).textTheme.labelLarge?.copyWith(color: Theme.of(context).colorScheme.primary),
      ),
    );
  }

  Widget _resultTile(Resource item) {
    final ColorScheme scheme = Theme.of(context).colorScheme;

    return ListTile(
      dense: true,
      leading: Icon(
        iconForKind(item.kind, isDir: item.isDir),
        color: item.isDir ? scheme.primary : scheme.onSurfaceVariant,
      ),
      title: Text(
        item.isDir ? '${item.name}/' : item.name,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
      ),
      subtitle: Text(
        item.path,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: TextStyle(fontSize: 11, color: scheme.onSurfaceVariant),
      ),
      trailing: item.isDir
          ? Text('${item.itemCount ?? 0} 项', style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant))
          : Text(formatBytes(item.size), style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant)),
      onTap: () => item.isDir ? _openDir(item) : _openFile(item),
    );
  }
}
