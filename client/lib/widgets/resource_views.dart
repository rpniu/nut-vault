import 'package:material_ui/material_ui.dart';

import '../core/theme.dart';
import '../format/display.dart';
import '../models/resource.dart';
import 'glass_surface.dart';

/// 列表视图（决策 54）。
///
/// 采用 Apple Inset Grouped 卡片列表：统一圆角图标底托、等宽数字对齐元数据与内缩分割线。
class ResourceListView extends StatelessWidget {
  const ResourceListView({
    super.key,
    required this.items,
    required this.controller,
    required this.onOpenDir,
    this.onOpenFile,
    this.topPadding = 10,
  });

  final List<Resource> items;
  final ScrollController controller;
  final ValueChanged<Resource> onOpenDir;
  final ValueChanged<Resource>? onOpenFile;

  /// 顶部留白，用于悬浮毛玻璃工具栏穿透滚动时避让初始第一项。
  final double topPadding;

  @override
  Widget build(BuildContext context) {
    final ColorScheme scheme = Theme.of(context).colorScheme;
    final VaultColors vault = context.vaultColors;

    return LayoutBuilder(
      builder: (BuildContext context, BoxConstraints constraints) {
        // 超宽屏限制列表行最大阅读宽度，避免文件名与右侧大小/时间跨距过远造成视觉疲劳。
        final double horizontal = constraints.maxWidth > 1040
            ? (constraints.maxWidth - 1000) / 2
            : 16;
        return ListView.builder(
          controller: controller,
          padding: EdgeInsets.fromLTRB(horizontal, topPadding, horizontal, 20),
      itemCount: items.length,
      itemBuilder: (BuildContext context, int index) {
        final Resource item = items[index];
        final bool isFirst = index == 0;
        final bool isLast = index == items.length - 1;
        final Color tint = vault.colorForKind(item.kind, isDir: item.isDir);

        final BorderRadius radius = BorderRadius.vertical(
          top: isFirst ? const Radius.circular(16) : Radius.zero,
          bottom: isLast ? const Radius.circular(16) : Radius.zero,
        );

        return Container(
          decoration: BoxDecoration(
            color: scheme.surfaceContainerLowest,
            borderRadius: radius,
            border: Border(
              left: BorderSide(color: scheme.outlineVariant, width: 0.8),
              right: BorderSide(color: scheme.outlineVariant, width: 0.8),
              top: isFirst ? BorderSide(color: scheme.outlineVariant, width: 0.8) : BorderSide.none,
              bottom: isLast ? BorderSide(color: scheme.outlineVariant, width: 0.8) : BorderSide.none,
            ),
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              Material(
                color: Colors.transparent,
                borderRadius: radius,
                child: InkWell(
                  borderRadius: radius,
                  hoverColor: scheme.onSurface.withValues(alpha: 0.035),
                  onTap: () => item.isDir ? onOpenDir(item) : onOpenFile?.call(item),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
                    child: Row(
                      children: <Widget>[
                        SquircleIconBadge(
                          icon: iconForKind(item.kind, isDir: item.isDir),
                          color: tint,
                          size: 38,
                          iconSize: 20,
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            mainAxisSize: MainAxisSize.min,
                            children: <Widget>[
                              Row(
                                children: <Widget>[
                                  Flexible(
                                    child: Text(
                                      item.isDir ? '${item.name}/' : item.name,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: TextStyle(
                                        fontSize: 14.5,
                                        fontWeight: FontWeight.w500,
                                        letterSpacing: -0.1,
                                        color: scheme.onSurface,
                                      ),
                                    ),
                                  ),
                                  if (item.encrypted) ...<Widget>[
                                    const SizedBox(width: 6),
                                    Icon(Icons.lock_rounded, size: 13, color: vault.warning),
                                  ],
                                ],
                              ),
                              if (item.tags.isNotEmpty) ...<Widget>[
                                const SizedBox(height: 4),
                                Wrap(
                                  spacing: 5,
                                  runSpacing: 3,
                                  children: item.tags.take(4).map((String tag) {
                                    return Container(
                                      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 1.5),
                                      decoration: BoxDecoration(
                                        color: scheme.primary.withValues(alpha: 0.09),
                                        borderRadius: BorderRadius.circular(999),
                                      ),
                                      child: Text(
                                        '#$tag',
                                        style: TextStyle(
                                          fontSize: 11.5,
                                          fontWeight: FontWeight.w500,
                                          color: scheme.primary,
                                        ),
                                      ),
                                    );
                                  }).toList(),
                                ),
                              ],
                            ],
                          ),
                        ),
                        const SizedBox(width: 12),
                        Column(
                          mainAxisAlignment: MainAxisAlignment.center,
                          crossAxisAlignment: CrossAxisAlignment.end,
                          children: <Widget>[
                            Text(
                              item.isDir ? '${item.itemCount ?? 0} 项' : formatBytes(item.size),
                              style: TextStyle(
                                fontSize: 12.5,
                                fontWeight: FontWeight.w500,
                                color: scheme.onSurfaceVariant,
                                fontFeatures: const <FontFeature>[FontFeature.tabularFigures()],
                              ),
                            ),
                            const SizedBox(height: 2),
                            Text(
                              formatTime(item.updatedAt),
                              style: TextStyle(
                                fontSize: 11.5,
                                color: scheme.onSurfaceVariant.withValues(alpha: 0.85),
                                fontFeatures: const <FontFeature>[FontFeature.tabularFigures()],
                              ),
                            ),
                          ],
                        ),
                        if (item.isDir) ...<Widget>[
                          const SizedBox(width: 6),
                          Icon(
                            Icons.chevron_right_rounded,
                            size: 18,
                            color: scheme.onSurfaceVariant.withValues(alpha: 0.6),
                          ),
                        ],
                      ],
                    ),
                  ),
                ),
              ),
              if (!isLast)
                Padding(
                  padding: const EdgeInsets.only(left: 64),
                  child: Divider(height: 0.8, thickness: 0.8, color: scheme.outlineVariant),
                ),
            ],
          ),
        );
          },
        );
      },
    );
  }
}

/// 网格视图，图片与视频显示服务端缩略图（决策 28、54）。
///
/// 画廊级卡片：同心圆角、微弱阴影、媒体优先占幅，视频角标采用轻盈的毛玻璃播放胶囊。
class ResourceGridView extends StatelessWidget {
  const ResourceGridView({
    super.key,
    required this.items,
    required this.controller,
    required this.thumbnailUrl,
    required this.imageHeaders,
    required this.onOpenDir,
    this.onOpenFile,
    this.topPadding = 10,
  });

  final List<Resource> items;
  final ScrollController controller;
  final String Function(String id) thumbnailUrl;
  final Map<String, String> imageHeaders;
  final ValueChanged<Resource> onOpenDir;
  final ValueChanged<Resource>? onOpenFile;

  /// 顶部留白，用于悬浮毛玻璃工具栏穿透滚动时避让初始第一行卡片。
  final double topPadding;

  @override
  Widget build(BuildContext context) {
    final ColorScheme scheme = Theme.of(context).colorScheme;
    final VaultColors vault = context.vaultColors;
    // 根据系统字号缩放比例动态扩展网格卡片高度，避免大字号下底部标题溢出或挤压缩略图。
    final double textScale = MediaQuery.textScalerOf(context).scale(1.0).clamp(1.0, 2.0);
    final double cardExtent = 204 + (textScale - 1.0) * 44;

    return GridView.builder(
      controller: controller,
      padding: EdgeInsets.fromLTRB(16, topPadding, 16, 20),
      gridDelegate: SliverGridDelegateWithMaxCrossAxisExtent(
        maxCrossAxisExtent: 196,
        mainAxisExtent: cardExtent,
        crossAxisSpacing: 14,
        mainAxisSpacing: 14,
      ),
      itemCount: items.length,
      itemBuilder: (BuildContext context, int index) {
        final Resource item = items[index];

        return Container(
          decoration: BoxDecoration(
            color: scheme.surfaceContainerLowest,
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: scheme.outlineVariant, width: 0.8),
            boxShadow: <BoxShadow>[
              BoxShadow(
                color: vault.subtleCardShadow,
                blurRadius: 14,
                offset: const Offset(0, 4),
              ),
            ],
          ),
          clipBehavior: Clip.antiAlias,
          child: Material(
            color: Colors.transparent,
            child: InkWell(
              onTap: () => item.isDir ? onOpenDir(item) : onOpenFile?.call(item),
              hoverColor: scheme.onSurface.withValues(alpha: 0.03),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: <Widget>[
                  Expanded(
                    child: Stack(
                      fit: StackFit.expand,
                      children: <Widget>[
                        _preview(context, item),
                        if (item.encrypted)
                          Positioned(
                            top: 8,
                            right: 8,
                            child: GlassSurface(
                              darkOverlay: true,
                              borderRadius: BorderRadius.circular(999),
                              padding: const EdgeInsets.all(5),
                              blurSigma: 12,
                              child: const Icon(Icons.lock_rounded, size: 12, color: Colors.white),
                            ),
                          ),
                      ],
                    ),
                  ),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(10, 9, 10, 10),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: <Widget>[
                        Text(
                          item.isDir ? '${item.name}/' : item.name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 13,
                            fontWeight: FontWeight.w500,
                            letterSpacing: -0.1,
                            color: scheme.onSurface,
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          item.isDir ? '${item.itemCount ?? 0} 项' : formatBytes(item.size),
                          style: TextStyle(
                            fontSize: 11.5,
                            color: scheme.onSurfaceVariant,
                            fontFeatures: const <FontFeature>[FontFeature.tabularFigures()],
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }

  Widget _preview(BuildContext context, Resource item) {
    final ColorScheme scheme = Theme.of(context).colorScheme;
    final VaultColors vault = context.vaultColors;
    final Color tint = vault.colorForKind(item.kind, isDir: item.isDir);
    final bool hasThumbnail = item.kind == 'image' || item.kind == 'video';

    if (item.isDir || !hasThumbnail || item.encrypted) {
      return Container(
        decoration: BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: <Color>[
              tint.withValues(alpha: 0.08),
              tint.withValues(alpha: 0.16),
            ],
          ),
        ),
        alignment: Alignment.center,
        child: SquircleIconBadge(
          icon: iconForKind(item.kind, isDir: item.isDir),
          color: tint,
          size: 56,
          iconSize: 30,
        ),
      );
    }

    final Widget thumbnail = Image.network(
      thumbnailUrl(item.id),
      headers: imageHeaders,
      fit: BoxFit.cover,
      errorBuilder: (BuildContext context, Object error, StackTrace? stack) => Container(
        color: scheme.surfaceContainerHigh,
        alignment: Alignment.center,
        child: Icon(
          item.kind == 'video' ? Icons.movie_outlined : Icons.broken_image_outlined,
          color: scheme.onSurfaceVariant,
        ),
      ),
    );
    if (item.kind == 'image') return thumbnail;

    // 视频与图片共用服务端 JPEG 缩略图，毛玻璃播放标识用于区分可播放资源。
    return Stack(
      fit: StackFit.expand,
      children: <Widget>[
        thumbnail,
        Center(
          child: GlassSurface(
            darkOverlay: true,
            borderRadius: BorderRadius.circular(999),
            padding: const EdgeInsets.all(9),
            blurSigma: 14,
            child: const Icon(Icons.play_arrow, color: Colors.white, size: 24),
          ),
        ),
      ],
    );
  }
}
