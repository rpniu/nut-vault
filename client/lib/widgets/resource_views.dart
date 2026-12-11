import 'package:material_ui/material_ui.dart';

import '../format/display.dart';
import '../models/resource.dart';

/// 列表视图（决策 54）。
class ResourceListView extends StatelessWidget {
  const ResourceListView({
    super.key,
    required this.items,
    required this.controller,
    required this.onOpenDir,
    this.onOpenFile,
  });

  final List<Resource> items;
  final ScrollController controller;
  final ValueChanged<Resource> onOpenDir;
  final ValueChanged<Resource>? onOpenFile;

  @override
  Widget build(BuildContext context) {
    final ColorScheme scheme = Theme.of(context).colorScheme;

    return ListView.separated(
      controller: controller,
      itemCount: items.length,
      separatorBuilder: (BuildContext context, int index) => const Divider(height: 1),
      itemBuilder: (BuildContext context, int index) {
        final Resource item = items[index];
        return ListTile(
          leading: Icon(
            iconForKind(item.kind, isDir: item.isDir),
            color: item.isDir ? scheme.primary : scheme.onSurfaceVariant,
          ),
          title: Text(
            item.isDir ? '${item.name}/' : item.name,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
          subtitle: item.tags.isEmpty
              ? null
              : Text(item.tags.map((String tag) => '#$tag').join(' '), maxLines: 1, overflow: TextOverflow.ellipsis),
          trailing: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            crossAxisAlignment: CrossAxisAlignment.end,
            children: <Widget>[
              Text(
                item.isDir ? '${item.itemCount ?? 0} 项' : formatBytes(item.size),
                style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant),
              ),
              Text(
                formatTime(item.updatedAt),
                style: TextStyle(fontSize: 11, color: scheme.onSurfaceVariant),
              ),
            ],
          ),
          onTap: () => item.isDir ? onOpenDir(item) : onOpenFile?.call(item),
        );
      },
    );
  }
}

/// 网格视图，图片与视频显示服务端缩略图（决策 28、54）。
class ResourceGridView extends StatelessWidget {
  const ResourceGridView({
    super.key,
    required this.items,
    required this.controller,
    required this.thumbnailUrl,
    required this.imageHeaders,
    required this.onOpenDir,
    this.onOpenFile,
  });

  final List<Resource> items;
  final ScrollController controller;
  final String Function(String id) thumbnailUrl;
  final Map<String, String> imageHeaders;
  final ValueChanged<Resource> onOpenDir;
  final ValueChanged<Resource>? onOpenFile;

  @override
  Widget build(BuildContext context) {
    final ColorScheme scheme = Theme.of(context).colorScheme;

    return GridView.builder(
      controller: controller,
      padding: const EdgeInsets.all(12),
      gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
        maxCrossAxisExtent: 180,
        mainAxisExtent: 190,
        crossAxisSpacing: 12,
        mainAxisSpacing: 12,
      ),
      itemCount: items.length,
      itemBuilder: (BuildContext context, int index) {
        final Resource item = items[index];

        return InkWell(
          borderRadius: BorderRadius.circular(10),
          onTap: () => item.isDir ? onOpenDir(item) : onOpenFile?.call(item),
          child: Container(
            decoration: BoxDecoration(
              border: Border.all(color: scheme.outlineVariant),
              borderRadius: BorderRadius.circular(10),
            ),
            clipBehavior: Clip.antiAlias,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: <Widget>[
                Expanded(child: _preview(context, item)),
                Padding(
                  padding: const EdgeInsets.fromLTRB(8, 6, 8, 8),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      Text(
                        item.isDir ? '${item.name}/' : item.name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(fontSize: 12.5),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        item.isDir ? '${item.itemCount ?? 0} 项' : formatBytes(item.size),
                        style: TextStyle(fontSize: 11, color: scheme.onSurfaceVariant),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  Widget _preview(BuildContext context, Resource item) {
    final ColorScheme scheme = Theme.of(context).colorScheme;
    final bool hasThumbnail = item.kind == 'image' || item.kind == 'video';

    if (item.isDir || !hasThumbnail || item.encrypted) {
      return Container(
        color: scheme.surfaceContainerHighest.withValues(alpha: 0.4),
        alignment: Alignment.center,
        child: Icon(
          iconForKind(item.kind, isDir: item.isDir),
          size: 36,
          color: item.isDir ? scheme.primary : scheme.onSurfaceVariant,
        ),
      );
    }

    final Widget thumbnail = Image.network(
      thumbnailUrl(item.id),
      headers: imageHeaders,
      fit: BoxFit.cover,
      errorBuilder: (BuildContext context, Object error, StackTrace? stack) => Container(
        color: scheme.surfaceContainerHighest.withValues(alpha: 0.4),
        alignment: Alignment.center,
        child: Icon(
          item.kind == 'video' ? Icons.movie_outlined : Icons.broken_image_outlined,
          color: scheme.onSurfaceVariant,
        ),
      ),
    );
    if (item.kind == 'image') return thumbnail;

    // 视频与图片共用服务端 JPEG 缩略图，播放标识用于区分可播放资源。
    return Stack(
      fit: StackFit.expand,
      children: <Widget>[
        thumbnail,
        const Center(
          child: DecoratedBox(
            decoration: BoxDecoration(color: Colors.black54, shape: BoxShape.circle),
            child: Padding(
              padding: EdgeInsets.all(8),
              child: Icon(Icons.play_arrow, color: Colors.white, size: 28),
            ),
          ),
        ),
      ],
    );
  }
}
