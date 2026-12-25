import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core/theme.dart';
import '../format/display.dart';
import '../models/resource.dart';
import '../services/browser_providers.dart';

import '../services/local_saved_providers.dart';

/// 目录树：从根目录开始逐层展开，子目录按需加载（决策 51、53）。
///
/// 「根目录」与「本地已保存」合并在同一位置分组中，点击右侧箭头展开切换。
class DirectoryTree extends ConsumerStatefulWidget {
  const DirectoryTree({
    super.key,
    this.onSelected,
    this.onOpenLocalSaved,
  });

  /// 选中目录后的回调，移动端用来关闭抽屉。
  final VoidCallback? onSelected;

  /// 点击「本地已保存」后的回调。
  final VoidCallback? onOpenLocalSaved;

  @override
  ConsumerState<DirectoryTree> createState() => _DirectoryTreeState();
}

class _DirectoryTreeState extends ConsumerState<DirectoryTree> {
  bool _locationExpanded = false;

  @override
  Widget build(BuildContext context) {
    final AsyncValue<List<Resource>> roots = ref.watch(directoryChildrenProvider('/'));
    final String currentPath = ref.watch(currentPathProvider);
    final ColorScheme scheme = Theme.of(context).colorScheme;
    final VaultColors vault = context.vaultColors;
    final bool rootSelected = currentPath == '/';
    final int savedCount = widget.onOpenLocalSaved == null
        ? 0
        : (ref.watch(localSavedProvider).value?.length ?? 0);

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
        _SidebarRow(
          selected: rootSelected,
          leading: Icon(
            Icons.home_rounded,
            size: 20,
            color: rootSelected ? scheme.primary : scheme.onSurfaceVariant,
          ),
          label: '根目录',
          indent: 10,
          trailing: widget.onOpenLocalSaved == null
              ? null
              : _ExpandChevron(
                  expanded: _locationExpanded,
                  label: _locationExpanded ? '收起位置菜单' : '展开位置菜单',
                  selected: rootSelected,
                  onTap: () => setState(() => _locationExpanded = !_locationExpanded),
                ),
          onTap: () {
            ref.read(currentPathProvider.notifier).enter('/');
            widget.onSelected?.call();
          },
        ),
        if (_locationExpanded && widget.onOpenLocalSaved != null)
          _SidebarRow(
            selected: false,
            indent: 26,
            leading: Icon(
              Icons.lock_outline_rounded,
              size: 19,
              color: vault.archiveTint,
            ),
            label: '本地已保存',
            count: savedCount > 0 ? savedCount : null,
            onTap: () {
              widget.onSelected?.call();
              widget.onOpenLocalSaved?.call();
            },
          ),
        const SizedBox(height: 10),
        Padding(
          padding: const EdgeInsets.fromLTRB(10, 2, 10, 6),
          child: Text(
            '文件夹',
            style: TextStyle(
              fontSize: 11,
              fontWeight: FontWeight.w600,
              letterSpacing: 0.4,
              color: scheme.onSurfaceVariant,
            ),
          ),
        ),
        ...roots.when(
          data: (List<Resource> dirs) => dirs
              .map((Resource dir) => _DirectoryNode(directory: dir, depth: 0, onSelected: widget.onSelected))
              .toList(),
          loading: () => <Widget>[
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 16),
              child: Center(child: SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))),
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
                      ref.invalidate(directoryChildrenProvider);
                      ref.read(resourceListProvider.notifier).refresh();
                    },
                    icon: const Icon(Icons.refresh_rounded, size: 15),
                    label: const Text('重试', style: TextStyle(fontSize: 12)),
                  ),
                ],
              ),
            ),
          ],
        ),
      ],
    );
  }
}

/// 统一的右侧 44×44dp 展开/折叠箭头按钮。
class _ExpandChevron extends StatelessWidget {
  const _ExpandChevron({
    required this.expanded,
    required this.label,
    required this.selected,
    required this.onTap,
  });

  final bool expanded;
  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final ColorScheme scheme = Theme.of(context).colorScheme;
    return Semantics(
      button: true,
      label: label,
      child: Tooltip(
        message: expanded ? '折叠' : '展开',
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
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
                child: AnimatedRotation(
                  turns: expanded ? 0.25 : 0,
                  duration: (MediaQuery.maybeDisableAnimationsOf(context) ?? false)
                      ? Duration.zero
                      : const Duration(milliseconds: 160),
                  curve: Curves.easeOutCubic,
                  child: Icon(
                    Icons.chevron_right_rounded,
                    size: 20,
                    color: selected ? scheme.primary : scheme.onSurfaceVariant,
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Finder 风格的圆角胶囊侧栏项：展开/折叠按钮固定在右侧并保证 ≥44×44dp 热区，
/// 避免移动端误触打开文件夹并关闭抽屉。
class _SidebarRow extends StatelessWidget {
  const _SidebarRow({
    required this.selected,
    required this.leading,
    required this.label,
    required this.onTap,
    this.indent = 10,
    this.trailing,
    this.count,
  });

  final bool selected;
  final Widget leading;
  final String label;
  final VoidCallback onTap;
  final double indent;
  final Widget? trailing;
  final int? count;

  @override
  Widget build(BuildContext context) {
    final ColorScheme scheme = Theme.of(context).colorScheme;
    return Material(
      color: selected ? scheme.primaryContainer : Colors.transparent,
      borderRadius: BorderRadius.circular(10),
      child: InkWell(
        borderRadius: BorderRadius.circular(10),
        hoverColor: selected
            ? scheme.primaryContainer
            : scheme.onSurface.withValues(alpha: 0.05),
        onTap: onTap,
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 46),
          child: Row(
            children: <Widget>[
              SizedBox(width: indent),
              leading,
              const SizedBox(width: 10),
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
    );
  }
}

/// 目录树中的一层节点。
class _DirectoryNode extends ConsumerStatefulWidget {
  const _DirectoryNode({required this.directory, this.depth = 0, this.onSelected});

  final Resource directory;
  final int depth;
  final VoidCallback? onSelected;

  @override
  ConsumerState<_DirectoryNode> createState() => _DirectoryNodeState();
}

class _DirectoryNodeState extends ConsumerState<_DirectoryNode> {
  bool _expanded = false;

  @override
  Widget build(BuildContext context) {
    final String path = widget.directory.path;
    final bool selected = ref.watch(currentPathProvider) == path;
    final ColorScheme scheme = Theme.of(context).colorScheme;
    final VaultColors vault = context.vaultColors;

    return Column(
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        _SidebarRow(
          selected: selected,
          indent: 10.0 + widget.depth * 16,
          leading: Icon(
            _expanded ? Icons.folder_open_rounded : Icons.folder_rounded,
            size: 20,
            color: selected ? scheme.primary : vault.folderTint.withValues(alpha: 0.9),
          ),
          label: widget.directory.name,
          count: widget.directory.itemCount,
          trailing: Semantics(
            button: true,
            label: _expanded ? '折叠 ${widget.directory.name}' : '展开 ${widget.directory.name}',
            child: Tooltip(
              message: _expanded ? '折叠' : '展开',
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: () => setState(() => _expanded = !_expanded),
                child: SizedBox(
                  width: 44,
                  height: 44,
                  child: Center(
                    child: Container(
                      width: 28,
                      height: 28,
                      decoration: BoxDecoration(
                        color: scheme.onSurface.withValues(alpha: _expanded ? 0.08 : 0.04),
                        borderRadius: BorderRadius.circular(8),
                      ),
                      child: AnimatedRotation(
                        turns: _expanded ? 0.25 : 0,
                        duration: (MediaQuery.maybeDisableAnimationsOf(context) ?? false)
                            ? Duration.zero
                            : const Duration(milliseconds: 160),
                        curve: Curves.easeOutCubic,
                        child: Icon(
                          Icons.chevron_right_rounded,
                          size: 20,
                          color: selected ? scheme.primary : scheme.onSurfaceVariant,
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
          onTap: () {
            ref.read(currentPathProvider.notifier).enter(path);
            widget.onSelected?.call();
          },
        ),
        if (_expanded) _children(),
      ],
    );
  }

  Widget _children() {
    final AsyncValue<List<Resource>> children = ref.watch(directoryChildrenProvider(widget.directory.path));

    return children.when(
      data: (List<Resource> dirs) {
        if (dirs.isEmpty) {
          return const SizedBox.shrink();
        }
        return Column(
          mainAxisSize: MainAxisSize.min,
          children: dirs
              .map((Resource dir) => _DirectoryNode(
                    directory: dir,
                    depth: widget.depth + 1,
                    onSelected: widget.onSelected,
                  ))
              .toList(),
        );
      },
      loading: () => Padding(
        padding: EdgeInsets.only(left: 34.0 + widget.depth * 14, top: 6, bottom: 6),
        child: const Align(
          alignment: Alignment.centerLeft,
          child: SizedBox(width: 14, height: 14, child: CircularProgressIndicator(strokeWidth: 2)),
        ),
      ),
      error: (Object error, StackTrace _) => Padding(
        padding: EdgeInsets.only(left: 34.0 + widget.depth * 14, top: 4, bottom: 4),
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
