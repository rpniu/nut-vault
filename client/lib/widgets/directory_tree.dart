import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../format/display.dart';
import '../models/resource.dart';
import '../services/browser_providers.dart';

/// 目录树：从根目录开始逐层展开，子目录按需加载（决策 51、53）。
class DirectoryTree extends ConsumerWidget {
  const DirectoryTree({super.key, this.onSelected});

  /// 选中目录后的回调，移动端用来关闭抽屉。
  final VoidCallback? onSelected;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final AsyncValue<List<Resource>> roots = ref.watch(directoryChildrenProvider('/'));

    return ListView(
      padding: const EdgeInsets.symmetric(vertical: 8),
      children: <Widget>[
        ListTile(
          dense: true,
          leading: const Icon(Icons.home_outlined, size: 18),
          title: const Text('根目录'),
          selected: ref.watch(currentPathProvider) == '/',
          onTap: () {
            ref.read(currentPathProvider.notifier).enter('/');
            onSelected?.call();
          },
        ),
        ...roots.when(
          data: (List<Resource> dirs) => dirs
              .map((Resource dir) => _DirectoryNode(directory: dir, depth: 1, onSelected: onSelected))
              .toList(),
          loading: () => <Widget>[
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 12),
              child: Center(child: SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))),
            ),
          ],
          error: (Object error, StackTrace _) => <Widget>[
            Padding(
              padding: const EdgeInsets.all(12),
              child: Text('目录加载失败：$error', style: TextStyle(color: Theme.of(context).colorScheme.error, fontSize: 12)),
            ),
          ],
        ),
      ],
    );
  }
}

/// 目录树中的一层节点。
class _DirectoryNode extends ConsumerStatefulWidget {
  const _DirectoryNode({required this.directory, this.depth = 1, this.onSelected});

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

    return Column(
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        InkWell(
          onTap: () {
            ref.read(currentPathProvider.notifier).enter(path);
            widget.onSelected?.call();
          },
          child: Padding(
            padding: EdgeInsets.only(left: 8.0 + widget.depth * 14, right: 8, top: 6, bottom: 6),
            child: Row(
              children: <Widget>[
                InkWell(
                  onTap: () => setState(() => _expanded = !_expanded),
                  child: Icon(
                    _expanded ? Icons.expand_more : Icons.chevron_right,
                    size: 18,
                    color: scheme.onSurfaceVariant,
                  ),
                ),
                const SizedBox(width: 2),
                Icon(
                  _expanded ? Icons.folder_open : Icons.folder_outlined,
                  size: 18,
                  color: selected ? scheme.primary : scheme.onSurfaceVariant,
                ),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    widget.directory.name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 13,
                      color: selected ? scheme.primary : null,
                      fontWeight: selected ? FontWeight.w600 : null,
                    ),
                  ),
                ),
                if (widget.directory.itemCount != null)
                  Text(
                    '${widget.directory.itemCount}',
                    style: TextStyle(fontSize: 11, color: scheme.onSurfaceVariant),
                  ),
              ],
            ),
          ),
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
          return Padding(
            padding: EdgeInsets.only(left: 30.0 + widget.depth * 14),
            child: Text('（无子目录）', style: TextStyle(fontSize: 12, color: Theme.of(context).colorScheme.onSurfaceVariant)),
          );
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
        padding: EdgeInsets.only(left: 30.0 + widget.depth * 14, top: 6, bottom: 6),
        child: const SizedBox(width: 14, height: 14, child: CircularProgressIndicator(strokeWidth: 2)),
      ),
      error: (Object error, StackTrace _) => Padding(
        padding: EdgeInsets.only(left: 30.0 + widget.depth * 14),
        child: Text('加载失败', style: TextStyle(fontSize: 12, color: Theme.of(context).colorScheme.error)),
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

    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: Row(
        children: <Widget>[
          for (int i = 0; i < crumbs.length; i++) ...<Widget>[
            if (i > 0)
              Icon(Icons.chevron_right, size: 16, color: Theme.of(context).colorScheme.onSurfaceVariant),
            TextButton(
              style: TextButton.styleFrom(
                minimumSize: Size.zero,
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
              ),
              onPressed: i == crumbs.length - 1
                  ? null
                  : () => ref.read(currentPathProvider.notifier).enter(crumbs[i].path),
              child: Text(
                crumbs[i].label,
                style: TextStyle(
                  fontSize: 13,
                  color: i == crumbs.length - 1 ? Theme.of(context).colorScheme.onSurface : null,
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }
}
