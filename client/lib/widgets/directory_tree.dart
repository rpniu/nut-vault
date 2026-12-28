import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core/theme.dart';
import '../format/display.dart';
import '../models/resource.dart';
import '../services/api_service.dart';
import '../services/browser_providers.dart';
import '../services/local_saved_providers.dart';
import '../services/local_saved_service.dart';
import '../services/local_saved_tree.dart';
import '../services/providers.dart';

/// 按当前数据源返回指定目录下的子目录列表，供云端与本地共用同一套目录树组件。
AsyncValue<List<Resource>> _watchChildren(WidgetRef ref, BrowserSource source, String path) {
  if (source == BrowserSource.cloud) {
    return ref.watch(directoryChildrenProvider(path));
  }
  return ref
      .watch(localSavedProvider)
      .whenData((List<SavedResource> items) => buildLocalChildDirs(items, path));
}

/// 计算路径的所有祖先目录（不含自身），用于打开抽屉时自动展开当前路径。
List<String> ancestorPathsOf(String path) {
  final List<String> parts = path.split('/').where((String p) => p.isNotEmpty).toList();
  final List<String> ancestors = <String>[];
  String current = '';
  for (int i = 0; i < parts.length - 1; i++) {
    current = '$current/${parts[i]}';
    ancestors.add(current);
  }
  return ancestors;
}

String _treeKey(BrowserSource source, String path) => '${source.name}:$path';

/// 记录目录树各节点的展开状态（按数据源区分并持久化到本地），避免关闭抽屉或重启应用后丢失。
class ExpandedDirsNotifier extends Notifier<Set<String>> {
  void _persist(Set<String> next) {
    unawaited(ref.read(prefsProvider).setExpandedDirs(next));
  }

  @override
  Set<String> build() => Set<String>.from(ref.read(prefsProvider).expandedDirs);

  void toggle(BrowserSource source, String path) {
    final String key = _treeKey(source, path);
    final Set<String> next = Set<String>.from(state);
    if (!next.remove(key)) next.add(key);
    state = next;
    _persist(next);
  }

  void collapse(BrowserSource source, String path) {
    final String key = _treeKey(source, path);
    if (!state.contains(key)) return;
    final Set<String> next = Set<String>.from(state)..remove(key);
    state = next;
    _persist(next);
  }

  void expandAll(BrowserSource source, Iterable<String> paths) {
    final Set<String> next = Set<String>.from(state);
    bool changed = false;
    for (final String path in paths) {
      if (next.add(_treeKey(source, path))) changed = true;
    }
    if (changed) {
      state = next;
      _persist(next);
    }
  }

  /// 清理指定数据源的已展开目录记录（如退出登录时只清云端、保留本地）。
  void clearSource(BrowserSource source) {
    final String prefix = '${source.name}:';
    final Set<String> next = state.where((String k) => !k.startsWith(prefix)).toSet();
    if (next.length == state.length) return;
    state = next;
    _persist(next);
  }
}

final NotifierProvider<ExpandedDirsNotifier, Set<String>> expandedDirsProvider =
    NotifierProvider<ExpandedDirsNotifier, Set<String>>(ExpandedDirsNotifier.new);

/// 记录展开后确认无子目录的节点，避免继续显示无效展开箭头。
class ConfirmedEmptyDirsNotifier extends Notifier<Set<String>> {
  @override
  Set<String> build() => <String>{};

  void markEmpty(BrowserSource source, String path) {
    final String key = _treeKey(source, path);
    if (state.contains(key)) return;
    state = Set<String>.from(state)..add(key);
  }

  void clearSource(BrowserSource source) {
    final String prefix = '${source.name}:';
    final Set<String> next = state.where((String k) => !k.startsWith(prefix)).toSet();
    if (next.length != state.length) state = next;
  }
}

final NotifierProvider<ConfirmedEmptyDirsNotifier, Set<String>> confirmedEmptyDirsProvider =
    NotifierProvider<ConfirmedEmptyDirsNotifier, Set<String>>(ConfirmedEmptyDirsNotifier.new);

/// 侧边栏目录树：云端与本地共用同一套渲染代码，仅数据源环境不同（决策 51、53）。
///
/// 「位置」分组默认收束为一行显示当前数据源，点击展开切换另一源；
/// 下方「文件夹」分组支持**单击展开/折叠目录、双击跳转到目录**。
class DirectoryTree extends ConsumerStatefulWidget {
  const DirectoryTree({
    super.key,
    this.onSelected,
  });

  /// 选中目录或切换数据源后的回调，移动端用来关闭抽屉。
  final VoidCallback? onSelected;

  @override
  ConsumerState<DirectoryTree> createState() => _DirectoryTreeState();
}

class _DirectoryTreeState extends ConsumerState<DirectoryTree> {
  bool _locationExpanded = false;
  bool _rootExpanded = true;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _autoExpandAncestors();
    });
  }

  void _autoExpandAncestors() {
    final BrowserSource source = ref.read(browserSourceProvider);
    final String activePath = ref.read(
      source == BrowserSource.cloud ? currentPathProvider : localCurrentPathProvider,
    );
    final List<String> ancestors = ancestorPathsOf(activePath);
    if (ancestors.isNotEmpty) {
      ref.read(expandedDirsProvider.notifier).expandAll(source, ancestors);
    }
  }

  void _selectSource(BrowserSource target) {
    final BrowserSource current = ref.read(browserSourceProvider);
    setState(() => _locationExpanded = false);
    if (current != target) {
      ref.read(browserSourceProvider.notifier).select(target);
    } else if (target == BrowserSource.cloud) {
      ref.read(currentPathProvider.notifier).enter('/');
    } else {
      ref.read(localCurrentPathProvider.notifier).enter('/');
    }
    widget.onSelected?.call();
  }

  @override
  Widget build(BuildContext context) {
    final BrowserSource source = ref.watch(browserSourceProvider);
    final ColorScheme scheme = Theme.of(context).colorScheme;
    final VaultColors vault = context.vaultColors;
    final int savedCount = ref.watch(localSavedProvider).value?.length ?? 0;

    final bool isCloud = source == BrowserSource.cloud;
    final String cloudPath = ref.watch(currentPathProvider);
    final String localPath = ref.watch(localCurrentPathProvider);
    final bool atRoot = isCloud ? cloudPath == '/' : localPath == '/';

    final Widget currentRow = _SidebarRow(
      selected: atRoot,
      indent: 10,
      leading: Icon(
        isCloud ? Icons.cloud_outlined : Icons.lock_outline_rounded,
        size: 20,
        color: isCloud
            ? (atRoot ? scheme.primary : scheme.onSurfaceVariant)
            : (atRoot ? scheme.primary : vault.archiveTint),
      ),
      label: isCloud ? '云端' : '本地',
      count: !isCloud && savedCount > 0 ? savedCount : null,
      trailing: _TreeChevron(
        expanded: _locationExpanded,
        label: _locationExpanded ? '收起位置菜单' : '切换位置',
        selected: atRoot,
        onTap: () => setState(() => _locationExpanded = !_locationExpanded),
      ),
      onTap: () => setState(() => _locationExpanded = !_locationExpanded),
    );

    final Widget alternateRow = _SidebarRow(
      selected: false,
      indent: 10,
      leading: Icon(
        isCloud ? Icons.lock_outline_rounded : Icons.cloud_outlined,
        size: 19,
        color: isCloud ? vault.archiveTint : scheme.onSurfaceVariant,
      ),
      label: isCloud ? '本地' : '云端',
      count: isCloud && savedCount > 0 ? savedCount : null,
      onTap: () => _selectSource(isCloud ? BrowserSource.local : BrowserSource.cloud),
    );

    // 云端模式下直接同步主列表的加载与网络错误态：
    // 主页加载/重试时侧边栏同步转圈，主页报错时侧边栏同步报错，不再出现一边报错一边转圈。
    final ({bool loading, ApiException? networkError}) mainListSync = isCloud
        ? ref.watch(
            resourceListProvider.select((AsyncValue<ResourceListState> s) {
              if (s.isLoading && !s.hasValue) {
                return (loading: true, networkError: null);
              }
              final Object? err = s.error;
              if (!s.isLoading && s.hasError && err is ApiException && err.isNetworkError) {
                return (loading: false, networkError: err);
              }
              return (loading: false, networkError: null);
            }),
          )
        : (loading: false, networkError: null);
    final AsyncValue<List<Resource>> roots = mainListSync.loading
        ? const AsyncValue<List<Resource>>.loading()
        : mainListSync.networkError != null
            ? AsyncValue<List<Resource>>.error(mainListSync.networkError!, StackTrace.empty)
            : _watchChildren(ref, source, '/');

    return ListView(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
      children: <Widget>[
        Padding(
          padding: const EdgeInsets.fromLTRB(10, 4, 10, 6),
          child: Text(
            '位置',
            style: TextStyle(
              fontSize: 11,
              fontWeight: FontWeight.w600,
              letterSpacing: 0.4,
              color: scheme.onSurfaceVariant,
            ),
          ),
        ),
        currentRow,
        _AnimatedExpand(
          child: _locationExpanded ? alternateRow : const SizedBox.shrink(),
        ),
        const SizedBox(height: 10),
        Padding(
          padding: const EdgeInsets.fromLTRB(10, 2, 10, 6),
          child: Row(
            children: <Widget>[
              Text(
                '文件夹',
                style: TextStyle(
                  fontSize: 11,
                  fontWeight: FontWeight.w600,
                  letterSpacing: 0.4,
                  color: scheme.onSurfaceVariant,
                ),
              ),
              const Spacer(),
              Text(
                '单击展开 · 双击跳转',
                style: TextStyle(
                  fontSize: 10.5,
                  color: scheme.onSurfaceVariant.withValues(alpha: 0.78),
                ),
              ),
            ],
          ),
        ),
        _SidebarRow(
          selected: atRoot,
          indent: 6,
          semanticsHint: '单击展开或折叠，双击跳转到根目录',
          leadingIndicator: _TreeChevron(
            expanded: _rootExpanded,
            compact: true,
            muted: roots.asData?.value.isEmpty ?? false,
            label: _rootExpanded ? '折叠根目录' : '展开根目录',
            selected: atRoot,
            onTap: () => setState(() => _rootExpanded = !_rootExpanded),
          ),
          leading: Icon(
            _rootExpanded ? Icons.folder_open_rounded : Icons.folder_rounded,
            size: 20,
            color: atRoot ? scheme.primary : vault.folderTint.withValues(alpha: 0.9),
          ),
          label: '/',
          onTap: () => setState(() => _rootExpanded = !_rootExpanded),
          onDoubleTap: () {
            if (isCloud) {
              ref.read(currentPathProvider.notifier).enter('/');
            } else {
              ref.read(localCurrentPathProvider.notifier).enter('/');
            }
            widget.onSelected?.call();
          },
        ),
        _AnimatedExpand(
          child: _rootExpanded
              ? Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: roots.when(
                    data: (List<Resource> dirs) => dirs
                        .map(
                          (Resource dir) => _DirectoryNode(
                            source: source,
                            directory: dir,
                            depth: 1,
                            onSelected: widget.onSelected,
                          ),
                        )
                        .toList(),
                    loading: () => <Widget>[
                      const Padding(
                        padding: EdgeInsets.symmetric(vertical: 16),
                        child: Center(
                          child: SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2)),
                        ),
                      ),
                    ],
                    error: (Object error, StackTrace _) => <Widget>[
                      Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: <Widget>[
                            Text(
                              '目录加载失败：$error',
                              style: TextStyle(color: scheme.error, fontSize: 12),
                            ),
                            const SizedBox(height: 6),
                            TextButton.icon(
                              style: TextButton.styleFrom(
                                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                                minimumSize: const Size(0, 32),
                                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                              ),
                              onPressed: () {
                                ref.read(confirmedEmptyDirsProvider.notifier).clearSource(source);
                                if (isCloud) {
                                  ref.invalidate(directoryChildrenProvider);
                                  ref.read(resourceListProvider.notifier).refresh();
                                } else {
                                  ref.read(localSavedProvider.notifier).refresh();
                                }
                              },
                              icon: const Icon(Icons.refresh_rounded, size: 15),
                              label: const Text('重试', style: TextStyle(fontSize: 12)),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                )
              : const SizedBox.shrink(),
        ),
      ],
    );
  }
}

/// 与箭头旋转同步的 160ms 高度展开/折叠过渡容器。
class _AnimatedExpand extends StatelessWidget {
  const _AnimatedExpand({required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    final bool disableAnimations =
        MediaQuery.maybeDisableAnimationsOf(context) ?? false;
    return ClipRect(
      child: AnimatedSize(
        duration: disableAnimations
            ? Duration.zero
            : const Duration(milliseconds: 160),
        curve: Curves.easeOutCubic,
        alignment: Alignment.topCenter,
        child: child,
      ),
    );
  }
}

/// 统一的展开/折叠箭头指示器。
class _TreeChevron extends StatelessWidget {
  const _TreeChevron({
    required this.expanded,
    required this.label,
    required this.selected,
    required this.onTap,
    this.compact = false,
    this.muted = false,
  });

  final bool expanded;
  final String label;
  final bool selected;
  final VoidCallback onTap;
  final bool compact;
  final bool muted;

  @override
  Widget build(BuildContext context) {
    final ColorScheme scheme = Theme.of(context).colorScheme;
    final Color iconColor = muted
        ? scheme.onSurfaceVariant.withValues(alpha: 0.35)
        : (selected ? scheme.primary : scheme.onSurfaceVariant);
    final Widget icon = AnimatedRotation(
      turns: expanded ? 0.25 : 0,
      duration: (MediaQuery.maybeDisableAnimationsOf(context) ?? false)
          ? Duration.zero
          : const Duration(milliseconds: 160),
      curve: Curves.easeOutCubic,
      child: Icon(
        Icons.chevron_right_rounded,
        size: compact ? 18 : 20,
        color: iconColor,
      ),
    );
    if (compact) {
      return Semantics(
        button: !muted,
        label: label,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: muted ? null : onTap,
          child: SizedBox(width: 28, height: 40, child: Center(child: icon)),
        ),
      );
    }
    return Semantics(
      button: true,
      label: label,
      child: Tooltip(
        message: expanded ? '折叠' : '展开',
        child: InkWell(
          borderRadius: BorderRadius.circular(8),
          onTap: onTap,
          child: SizedBox(
            width: 44,
            height: 44,
            child: Center(
              child: Container(
                width: 28,
                height: 28,
                decoration: BoxDecoration(
                  color: scheme.onSurface.withValues(alpha: expanded ? 0.08 : 0.04),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: icon,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// 圆角胶囊侧栏项。
///
/// 目录行传入 [onDoubleTap] 时，整行单击展开/折叠、双击跳转到指定目录；
/// 右侧数量仅作展示，不会误触跳转。
class _SidebarRow extends StatelessWidget {
  const _SidebarRow({
    required this.selected,
    required this.leading,
    required this.label,
    required this.onTap,
    this.onDoubleTap,
    this.semanticsHint,
    this.indent = 10,
    this.leadingIndicator,
    this.trailing,
    this.count,
  });

  final bool selected;
  final Widget leading;
  final String label;
  final VoidCallback onTap;
  final VoidCallback? onDoubleTap;
  final String? semanticsHint;
  final double indent;
  final Widget? leadingIndicator;
  final Widget? trailing;
  final int? count;

  @override
  Widget build(BuildContext context) {
    final ColorScheme scheme = Theme.of(context).colorScheme;
    return Semantics(
      button: true,
      selected: selected,
      hint: semanticsHint,
      child: Material(
        color: selected ? scheme.primaryContainer : Colors.transparent,
        borderRadius: BorderRadius.circular(10),
        child: InkWell(
          borderRadius: BorderRadius.circular(10),
          hoverColor: selected
              ? scheme.primaryContainer
              : scheme.onSurface.withValues(alpha: 0.05),
          onTap: onTap,
          onDoubleTap: onDoubleTap,
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 46),
            child: Row(
              children: <Widget>[
                SizedBox(width: indent),
                if (leadingIndicator != null) ...<Widget>[
                  leadingIndicator!,
                  const SizedBox(width: 2),
                ],
                leading,
                const SizedBox(width: 8),
                Expanded(
                  child: Padding(
                    padding: const EdgeInsets.symmetric(vertical: 10),
                    child: Text(
                      label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 14,
                        letterSpacing: -0.1,
                        color: selected ? scheme.onPrimaryContainer : scheme.onSurface,
                        fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
                      ),
                    ),
                  ),
                ),
                if (count != null) ...<Widget>[
                  const SizedBox(width: 6),
                  Text(
                    '$count',
                    style: TextStyle(
                      fontSize: 11.5,
                      fontWeight: FontWeight.w500,
                      color: selected ? scheme.primary : scheme.onSurfaceVariant,
                      fontFeatures: const <FontFeature>[FontFeature.tabularFigures()],
                    ),
                  ),
                ],
                if (trailing != null)
                  trailing!
                else
                  const SizedBox(width: 12),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// 统一目录树节点（云端与本地共用，仅按 [source] 切换数据来源与路径状态）。
///
/// 单击整行展开/折叠子目录，双击整行跳转到该目录并触发 [onSelected]；
/// 左侧紧凑箭头仅作状态指示，与缩进紧邻避免层级脱节。
class _DirectoryNode extends ConsumerWidget {
  const _DirectoryNode({
    required this.source,
    required this.directory,
    this.depth = 0,
    this.onSelected,
  });

  final BrowserSource source;
  final Resource directory;
  final int depth;
  final VoidCallback? onSelected;

  void _enter(WidgetRef ref) {
    final String path = directory.path;
    if (source == BrowserSource.cloud) {
      ref.read(currentPathProvider.notifier).enter(path);
    } else {
      ref.read(localCurrentPathProvider.notifier).enter(path);
    }
    onSelected?.call();
  }

  void _toggle(WidgetRef ref, bool canExpand) {
    if (!canExpand) return;
    ref.read(expandedDirsProvider.notifier).toggle(source, directory.path);
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final bool isCloud = source == BrowserSource.cloud;
    final String path = directory.path;
    final String key = _treeKey(source, path);
    final bool selected = ref.watch(
      (isCloud ? currentPathProvider : localCurrentPathProvider)
          .select((String p) => p == path),
    );
    final bool expanded = ref.watch(
      expandedDirsProvider.select((Set<String> s) => s.contains(key)),
    );
    final bool confirmedEmpty = ref.watch(
      confirmedEmptyDirsProvider.select((Set<String> s) => s.contains(key)),
    );
    final bool canExpand = directory.itemCount != 0 && !confirmedEmpty;
    final ColorScheme scheme = Theme.of(context).colorScheme;
    final VaultColors vault = context.vaultColors;

    return Column(
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        _SidebarRow(
          selected: selected,
          indent: 6.0 + depth * 16,
          semanticsHint: canExpand ? '单击展开或折叠，双击跳转到目录' : '双击跳转到目录',
          leadingIndicator: _TreeChevron(
            expanded: expanded && canExpand,
            compact: true,
            muted: !canExpand,
            label: !canExpand
                ? '${directory.name}（无子目录）'
                : (expanded ? '折叠 ${directory.name}' : '展开 ${directory.name}'),
            selected: selected,
            onTap: () => _toggle(ref, canExpand),
          ),
          leading: Icon(
            expanded && canExpand ? Icons.folder_open_rounded : Icons.folder_rounded,
            size: 20,
            color: selected ? scheme.primary : vault.folderTint.withValues(alpha: 0.9),
          ),
          label: directory.name,
          count: directory.itemCount,
          onTap: () => _toggle(ref, canExpand),
          onDoubleTap: () => _enter(ref),
        ),
        _AnimatedExpand(
          child: (expanded && canExpand)
              ? _children(context, ref)
              : const SizedBox.shrink(),
        ),
      ],
    );
  }

  Widget _children(BuildContext context, WidgetRef ref) {
    final AsyncValue<List<Resource>> children =
        _watchChildren(ref, source, directory.path);

    return children.when(
      data: (List<Resource> dirs) {
        if (dirs.isEmpty) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (!context.mounted) return;
            ref.read(confirmedEmptyDirsProvider.notifier).markEmpty(source, directory.path);
            ref.read(expandedDirsProvider.notifier).collapse(source, directory.path);
          });
          return const SizedBox.shrink();
        }
        return Column(
          mainAxisSize: MainAxisSize.min,
          children: dirs
              .map(
                (Resource dir) => _DirectoryNode(
                  source: source,
                  directory: dir,
                  depth: depth + 1,
                  onSelected: onSelected,
                ),
              )
              .toList(),
        );
      },
      loading: () => Padding(
        padding: EdgeInsets.only(left: 34.0 + depth * 14, top: 6, bottom: 6),
        child: const Align(
          alignment: Alignment.centerLeft,
          child: SizedBox(width: 14, height: 14, child: CircularProgressIndicator(strokeWidth: 2)),
        ),
      ),
      error: (Object error, StackTrace _) => Padding(
        padding: EdgeInsets.only(left: 34.0 + depth * 14, top: 4, bottom: 4),
        child: Align(
          alignment: Alignment.centerLeft,
          child: Text('加载失败', style: TextStyle(fontSize: 12, color: Theme.of(context).colorScheme.error)),
        ),
      ),
    );
  }
}

/// 面包屑导航（决策 52）。
class BreadcrumbsBar extends ConsumerWidget {
  const BreadcrumbsBar({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final String path = ref.watch(currentPathProvider);
    final List<({String label, String path})> crumbs = breadcrumbsOf(path);
    final ColorScheme scheme = Theme.of(context).colorScheme;

    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: Row(
        children: <Widget>[
          for (int i = 0; i < crumbs.length; i++) ...<Widget>[
            if (i > 0)
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 2),
                child: Icon(Icons.chevron_right_rounded, size: 16, color: scheme.onSurfaceVariant.withValues(alpha: 0.7)),
              ),
            TextButton(
              style: TextButton.styleFrom(
                minimumSize: const Size(0, 32),
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
              ),
              onPressed: i == crumbs.length - 1
                  ? null
                  : () => ref.read(currentPathProvider.notifier).enter(crumbs[i].path),
              child: Text(
                crumbs[i].label,
                style: TextStyle(
                  fontSize: 13,
                  letterSpacing: -0.1,
                  fontWeight: i == crumbs.length - 1 ? FontWeight.w600 : FontWeight.w500,
                  color: i == crumbs.length - 1 ? scheme.onSurface : scheme.onSurfaceVariant,
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }
}
