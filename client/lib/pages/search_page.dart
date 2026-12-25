import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core/theme.dart';
import '../format/display.dart';
import '../models/resource.dart';
import '../services/api_service.dart';
import '../services/auth_providers.dart';
import '../services/browser_providers.dart';
import '../services/search_providers.dart';
import '../widgets/glass_surface.dart';
import 'preview_page.dart';

/// 搜索页：Spotlight 风格搜索栏、防抖实时搜索、语法提示与按类型分组（决策 41、68）。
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

  /// 切换类型筛选语法（FilterChip）：已包含时移除，未包含时追加。
  void _toggleTypeFilter(String tip) {
    final List<String> tokens = _controller.text
        .split(RegExp(r'\s+'))
        .where((String t) => t.isNotEmpty)
        .toList();
    if (tokens.contains(tip)) {
      tokens.removeWhere((String t) => t == tip);
    } else {
      tokens.add(tip);
    }
    final String next = tokens.join(' ');
    _controller.text = next;
    _controller.selection = TextSelection.collapsed(offset: next.length);
    _debounce?.cancel();
    setState(() {});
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
    final ResourceListState? data = ref.read(searchResultsProvider).value;
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => PreviewPage(
          initial: file,
          siblings: data?.items ?? <Resource>[file],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final AsyncValue<ResourceListState> async = ref.watch(searchResultsProvider);
    final String query = ref.watch(searchQueryProvider).trim();
    final ColorScheme scheme = Theme.of(context).colorScheme;
    final Set<String> activeTokens = _controller.text
        .split(RegExp(r'\s+'))
        .where((String t) => t.isNotEmpty)
        .toSet();

    return Scaffold(
      appBar: AppBar(
        toolbarHeight: 64,
        titleSpacing: 0,
        backgroundColor: scheme.surface,
        surfaceTintColor: scheme.surfaceTint,
        scrolledUnderElevation: 2,
        title: Padding(
          padding: const EdgeInsets.only(right: 16),
          child: TextField(
            controller: _controller,
            autofocus: true,
            textInputAction: TextInputAction.search,
            decoration: InputDecoration(
              hintText: '搜索：名称 / #标签 / :类型 / "内容"',
              prefixIcon: Icon(Icons.search_rounded, size: 19, color: scheme.onSurfaceVariant),
              border: OutlineInputBorder(
                borderRadius: BorderRadius.circular(999),
                borderSide: BorderSide.none,
              ),
              enabledBorder: OutlineInputBorder(
                borderRadius: BorderRadius.circular(999),
                borderSide: BorderSide(color: scheme.outlineVariant, width: 0.8),
              ),
              focusedBorder: OutlineInputBorder(
                borderRadius: BorderRadius.circular(999),
                borderSide: BorderSide(color: scheme.primary, width: 1.4),
              ),
              contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
              suffixIcon: _controller.text.isEmpty
                  ? null
                  : IconButton(
                      icon: const Icon(Icons.clear_rounded, size: 18),
                      tooltip: '清除',
                      constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
                      onPressed: _clear,
                    ),
            ),
            onChanged: (String value) {
              setState(() {}); // 更新清除按钮与 FilterChip 选中态。
              _onChanged(value);
            },
          ),
        ),
      ),
      body: Align(
        alignment: Alignment.topCenter,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 780),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              SizedBox(
                height: 52,
                child: ListView.separated(
                  scrollDirection: Axis.horizontal,
                  padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
                  itemCount: _syntaxTips.length,
                  separatorBuilder: (BuildContext context, int index) => const SizedBox(width: 8),
                  itemBuilder: (BuildContext context, int index) {
                    final String tip = _syntaxTips[index];
                    if (tip.startsWith(':')) {
                      final bool selected = activeTokens.contains(tip);
                      return FilterChip(
                        label: Text(tip),
                        selected: selected,
                        onSelected: (_) => _toggleTypeFilter(tip),
                      );
                    }
                    return ActionChip(
                      label: Text(tip),
                      onPressed: () => _insertTip(tip),
                    );
                  },
                ),
              ),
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
        ),
      ),
    );
  }

  Widget _emptyHint() {
    final ColorScheme scheme = Theme.of(context).colorScheme;
    return ListView(
      padding: const EdgeInsets.all(24),
      children: <Widget>[
        const SizedBox(height: 64),
        Center(
          child: SquircleIconBadge(
            icon: Icons.search_rounded,
            color: scheme.primary,
            size: 64,
            iconSize: 30,
          ),
        ),
        const SizedBox(height: 16),
        Text(
          '输入关键词开始搜索',
          textAlign: TextAlign.center,
          style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600, color: scheme.onSurface),
        ),
        const SizedBox(height: 8),
        Text(
          '可用语法：#标签 按标签、:图片 按类型、"内容" 搜正文\n'
          '多个条件之间是 AND 关系',
          textAlign: TextAlign.center,
          style: TextStyle(fontSize: 13.5, color: scheme.onSurfaceVariant, height: 1.7),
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
                ? () {
                    Navigator.of(context).popUntil((Route<dynamic> route) => route.isFirst);
                    ref.read(authProvider.notifier).showLogin();
                  }
                : () => ref.invalidate(searchResultsProvider),
            child: Text(expired ? '重新登录' : '重试'),
          ),
        ),
      ],
    );
  }

  Widget _results(ResourceListState data) {
    final ColorScheme scheme = Theme.of(context).colorScheme;
    if (data.items.isEmpty) {
      return ListView(
        padding: const EdgeInsets.all(24),
        children: <Widget>[
          const SizedBox(height: 64),
          Center(
            child: SquircleIconBadge(
              icon: Icons.search_off_rounded,
              color: scheme.onSurfaceVariant,
              size: 60,
              iconSize: 28,
            ),
          ),
          const SizedBox(height: 14),
          Text(
            '没有匹配的资源',
            textAlign: TextAlign.center,
            style: TextStyle(fontSize: 15, color: scheme.onSurfaceVariant),
          ),
        ],
      );
    }

    final Map<String, List<Resource>> grouped = groupResults(data.items);
    final List<String> keys = searchGroupOrder.where((String key) => grouped.containsKey(key)).toList();

    return ListView(
      controller: _scroll,
      padding: const EdgeInsets.fromLTRB(16, 4, 16, 20),
      children: <Widget>[
        Padding(
          padding: const EdgeInsets.fromLTRB(4, 4, 4, 6),
          child: Text(
            '共 ${data.total} 项',
            style: TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.w500,
              color: scheme.onSurfaceVariant,
              fontFeatures: const <FontFeature>[FontFeature.tabularFigures()],
            ),
          ),
        ),
        for (final String key in keys) ...<Widget>[
          _groupHeader(key, grouped[key]!.length),
          Container(
            decoration: BoxDecoration(
              color: scheme.surfaceContainerLowest,
              borderRadius: BorderRadius.circular(16),
              border: Border.all(color: scheme.outlineVariant, width: 0.8),
            ),
            clipBehavior: Clip.antiAlias,
            child: Column(
              children: <Widget>[
                for (int i = 0; i < grouped[key]!.length; i++) ...<Widget>[
                  _resultTile(grouped[key]![i]),
                  if (i < grouped[key]!.length - 1)
                    Padding(
                      padding: const EdgeInsets.only(left: 62),
                      child: Divider(height: 0.8, thickness: 0.8, color: scheme.outlineVariant),
                    ),
                ],
              ],
            ),
          ),
        ],
        if (data.loadingMore)
          const Padding(
            padding: EdgeInsets.symmetric(vertical: 14),
            child: Center(child: SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2))),
          ),
      ],
    );
  }

  Widget _groupHeader(String key, int count) {
    final String label = key == 'dir' ? '目录' : kindLabel(key);
    final ColorScheme scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.fromLTRB(4, 16, 4, 6),
      child: Text(
        '$label（$count）',
        style: TextStyle(
          fontSize: 12,
          fontWeight: FontWeight.w600,
          color: scheme.onSurfaceVariant,
          letterSpacing: 0.2,
        ),
      ),
    );
  }

  Widget _resultTile(Resource item) {
    final ColorScheme scheme = Theme.of(context).colorScheme;
    final VaultColors vault = context.vaultColors;
    final Color tint = vault.colorForKind(item.kind, isDir: item.isDir);

    return Material(
      color: Colors.transparent,
      child: InkWell(
        hoverColor: scheme.onSurface.withValues(alpha: 0.035),
        onTap: () => item.isDir ? _openDir(item) : _openFile(item),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
          child: Row(
            children: <Widget>[
              SquircleIconBadge(
                icon: iconForKind(item.kind, isDir: item.isDir),
                color: tint,
                size: 36,
                iconSize: 18,
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Text(
                      item.isDir ? '${item.name}/' : item.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(fontSize: 14, fontWeight: FontWeight.w500, color: scheme.onSurface),
                    ),
                    const SizedBox(height: 1),
                    Text(
                      item.path,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(fontSize: 11.5, color: scheme.onSurfaceVariant),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 10),
              Text(
                item.isDir ? '${item.itemCount ?? 0} 项' : formatBytes(item.size),
                style: TextStyle(
                  fontSize: 12,
                  color: scheme.onSurfaceVariant,
                  fontFeatures: const <FontFeature>[FontFeature.tabularFigures()],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
