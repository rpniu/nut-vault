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
    this.thumbnailUrl,
    this.imageHeaders = const <String, String>{},
    this.onOpenFile,
    this.selectedIds = const <String>{},
    this.onToggleSelect,
    this.onLongPressItem,
    this.topPadding = 10,
  });

  final List<Resource> items;
  final ScrollController controller;
  final ValueChanged<Resource> onOpenDir;
  final String Function(String id)? thumbnailUrl;
  final Map<String, String> imageHeaders;
  final ValueChanged<Resource>? onOpenFile;
  final Set<String> selectedIds;
  final ValueChanged<Resource>? onToggleSelect;
  final ValueChanged<Resource>? onLongPressItem;

  /// 顶部留白，用于悬浮毛玻璃工具栏穿透滚动时避让初始第一项。
  final double topPadding;

  @override
  Widget build(BuildContext context) {
    final ColorScheme scheme = Theme.of(context).colorScheme;
    final VaultColors vault = context.vaultColors;
    final bool selecting = selectedIds.isNotEmpty;

    return LayoutBuilder(
      builder: (BuildContext context, BoxConstraints constraints) {
        // 超宽屏限制列表行最大阅读宽度，避免文件名与右侧大小/时间跨距过远造成视觉疲劳。
        final double horizontal = constraints.maxWidth > 1040
            ? (constraints.maxWidth - 1000) / 2
            : 16;
        return ListView.builder(
          controller: controller,
          // 确保内容不足一屏时仍可下拉触发 RefreshIndicator。
          physics: const AlwaysScrollableScrollPhysics(),
          padding: EdgeInsets.fromLTRB(horizontal, topPadding, horizontal, selecting ? 96 : 20),
      itemCount: items.length,
      itemBuilder: (BuildContext context, int index) {
        final Resource item = items[index];
        final bool isFirst = index == 0;
        final bool isLast = index == items.length - 1;
        final bool selected = selectedIds.contains(item.id);
        final Color tint = vault.colorForKind(item.kind, isDir: item.isDir);

        final BorderRadius radius = BorderRadius.vertical(
          top: isFirst ? const Radius.circular(16) : Radius.zero,
          bottom: isLast ? const Radius.circular(16) : Radius.zero,
        );

        final bool isDark = Theme.of(context).brightness == Brightness.dark;
        return Container(
          decoration: BoxDecoration(
            color: selected
                ? scheme.primary.withValues(alpha: 0.08)
                : scheme.surfaceContainerLowest,
            borderRadius: radius,
            border: isDark
                ? Border(
                    left: BorderSide(color: scheme.outlineVariant, width: 0.6),
                    right: BorderSide(color: scheme.outlineVariant, width: 0.6),
                    top: isFirst ? BorderSide(color: scheme.outlineVariant, width: 0.6) : BorderSide.none,
                    bottom: isLast ? BorderSide(color: scheme.outlineVariant, width: 0.6) : BorderSide.none,
                  )
                : null,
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
                  onTap: () {
                    if (selecting) {
                      onToggleSelect?.call(item);
                    } else {
                      item.isDir ? onOpenDir(item) : onOpenFile?.call(item);
                    }
                  },
                  onLongPress: onLongPressItem == null ? null : () => onLongPressItem!(item),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
                    child: Row(
                      children: <Widget>[
                        if (selecting) ...<Widget>[
                          Semantics(
                            selected: selected,
                            label: selected ? '已选中' : '未选中',
                            child: Icon(
                              selected
                                  ? Icons.check_circle_rounded
                                  : Icons.radio_button_unchecked_rounded,
                              size: 20,
                              color: selected ? scheme.primary : scheme.onSurfaceVariant,
                            ),
                          ),
                          const SizedBox(width: 10),
                        ],
                        _leadingThumb(context, item, tint),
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
                                    Tooltip(
                                      message: '已加密',
                                      child: Icon(Icons.lock_rounded, size: 13, color: vault.warning),
                                    ),
                                  ],
                                ],
                              ),
                              if (item.tags.isNotEmpty) ...<Widget>[
                                const SizedBox(height: 4),
                                Wrap(
                                  spacing: 5,
                                  runSpacing: 3,
                                  children: <Widget>[
                                    ...item.tags.take(2).map((String tag) {
                                      return Container(
                                        padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 1.5),
                                        decoration: BoxDecoration(
                                          color: scheme.primary.withValues(alpha: 0.08),
                                          borderRadius: BorderRadius.circular(999),
                                        ),
                                        child: Text(
                                          '#$tag',
                                          style: TextStyle(
                                            fontSize: 12,
                                            fontWeight: FontWeight.w500,
                                            color: scheme.primary,
                                          ),
                                        ),
                                      );
                                    }),
                                    if (item.tags.length > 2)
                                      Padding(
                                        padding: const EdgeInsets.symmetric(vertical: 1.5),
                                        child: Text(
                                          '+${item.tags.length - 2}',
                                          style: TextStyle(
                                            fontSize: 12,
                                            fontWeight: FontWeight.w500,
                                            color: scheme.onSurfaceVariant,
                                          ),
                                        ),
                                      ),
                                  ],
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
                                fontSize: 12,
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
                  padding: const EdgeInsets.only(left: 66),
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

  /// 列表行左侧图标/缩略图：未加密的图片和视频显示 40x40 圆角缩略图，其余回退为图标徽章。
  Widget _leadingThumb(BuildContext context, Resource item, Color tint) {
    final bool hasThumbnail =
        thumbnailUrl != null && !item.isDir && !item.encrypted && (item.kind == 'image' || item.kind == 'video');
    final Widget fallback = SquircleIconBadge(
      icon: iconForKind(item.kind, isDir: item.isDir),
      color: tint,
      size: 40,
      iconSize: 20,
    );
    if (!hasThumbnail) return fallback;

    final ColorScheme scheme = Theme.of(context).colorScheme;
    final Widget image = Image.network(
      thumbnailUrl!(item.id),
      headers: imageHeaders,
      width: 40,
      height: 40,
      fit: BoxFit.contain,
      // 仅限制单边解码尺寸，避免强制拉伸破坏原图宽高比。
      cacheWidth: 120,
      loadingBuilder: (BuildContext context, Widget child, ImageChunkEvent? progress) {
        if (progress == null) return child;
        return Container(
          width: 40,
          height: 40,
          color: scheme.surfaceContainerHigh,
          alignment: Alignment.center,
          child: Icon(
            iconForKind(item.kind),
            size: 18,
            color: scheme.onSurfaceVariant.withValues(alpha: 0.45),
          ),
        );
      },
      errorBuilder: (BuildContext context, Object error, StackTrace? stack) => fallback,
    );

    return Container(
      width: 40,
      height: 40,
      decoration: BoxDecoration(
        color: scheme.surfaceContainerLow,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(
          color: scheme.outlineVariant.withValues(alpha: 0.6),
          width: 0.6,
        ),
      ),
      clipBehavior: Clip.antiAlias,
      child: item.kind == 'video'
          ? Stack(
              fit: StackFit.expand,
              children: <Widget>[
                image,
                Center(
                  child: Container(
                    width: 20,
                    height: 20,
                    decoration: BoxDecoration(
                      color: Colors.black.withValues(alpha: 0.48),
                      shape: BoxShape.circle,
                    ),
                    child: const Icon(Icons.play_arrow_rounded, color: Colors.white, size: 14),
                  ),
                ),
              ],
            )
          : image,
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
    this.thumbnailUrl,
    this.imageHeaders = const <String, String>{},
    required this.onOpenDir,
    this.onOpenFile,
    this.selectedIds = const <String>{},
    this.onToggleSelect,
    this.onLongPressItem,
    this.topPadding = 10,
  });

  final List<Resource> items;
  final ScrollController controller;
  final String Function(String id)? thumbnailUrl;
  final Map<String, String> imageHeaders;
  final ValueChanged<Resource> onOpenDir;
  final ValueChanged<Resource>? onOpenFile;
  final Set<String> selectedIds;
  final ValueChanged<Resource>? onToggleSelect;
  final ValueChanged<Resource>? onLongPressItem;

  /// 顶部留白，用于悬浮毛玻璃工具栏穿透滚动时避让初始第一行卡片。
  final double topPadding;

  @override
  Widget build(BuildContext context) {
    final ColorScheme scheme = Theme.of(context).colorScheme;
    final VaultColors vault = context.vaultColors;
    final bool selecting = selectedIds.isNotEmpty;
    // 根据系统字号缩放比例动态扩展网格卡片高度，避免大字号下底部标题溢出或挤压缩略图。
    final double textScale = MediaQuery.textScalerOf(context).scale(1.0).clamp(1.0, 2.0);
    final double cardExtent = 204 + (textScale - 1.0) * 44;

    return GridView.builder(
      controller: controller,
      // 确保内容不足一屏时仍可下拉触发 RefreshIndicator。
      physics: const AlwaysScrollableScrollPhysics(),
      padding: EdgeInsets.fromLTRB(16, topPadding, 16, selecting ? 96 : 20),
      gridDelegate: SliverGridDelegateWithMaxCrossAxisExtent(
        maxCrossAxisExtent: 196,
        mainAxisExtent: cardExtent,
        crossAxisSpacing: 14,
        mainAxisSpacing: 14,
      ),
      itemCount: items.length,
      itemBuilder: (BuildContext context, int index) {
        final Resource item = items[index];
        final bool selected = selectedIds.contains(item.id);

        return Container(
          decoration: BoxDecoration(
            color: selected
                ? scheme.primary.withValues(alpha: 0.08)
                : scheme.surfaceContainerLowest,
            borderRadius: BorderRadius.circular(14),
            border: Border.all(
              color: selected ? scheme.primary : scheme.outlineVariant,
              width: selected ? 1.5 : 0.8,
            ),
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
              onTap: () {
                if (selecting) {
                  onToggleSelect?.call(item);
                } else {
                  item.isDir ? onOpenDir(item) : onOpenFile?.call(item);
                }
              },
              onLongPress: onLongPressItem == null ? null : () => onLongPressItem!(item),
              hoverColor: scheme.onSurface.withValues(alpha: 0.03),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: <Widget>[
                  Expanded(
                    child: Stack(
                      fit: StackFit.expand,
                      children: <Widget>[
                        _preview(context, item),
                        if (selecting)
                          Positioned(
                            top: 8,
                            left: 8,
                            child: Semantics(
                              selected: selected,
                              label: selected ? '已选中' : '未选中',
                              child: Container(
                                width: 22,
                                height: 22,
                                decoration: BoxDecoration(
                                  color: selected
                                      ? scheme.primary
                                      : Colors.black.withValues(alpha: 0.35),
                                  shape: BoxShape.circle,
                                  border: Border.all(color: Colors.white, width: 1.5),
                                ),
                                child: selected
                                    ? const Icon(Icons.check_rounded, size: 14, color: Colors.white)
                                    : null,
                              ),
                            ),
                          ),
                        if (item.encrypted)
                          Positioned(
                            top: 8,
                            right: 8,
                            child: Tooltip(
                              message: '已加密',
                              child: Container(
                                padding: const EdgeInsets.all(5),
                                decoration: BoxDecoration(
                                  color: Colors.black.withValues(alpha: 0.55),
                                  shape: BoxShape.circle,
                                  border: Border.all(
                                    color: Colors.white.withValues(alpha: 0.22),
                                    width: 0.8,
                                  ),
                                ),
                                child: const Icon(Icons.lock_rounded, size: 12, color: Colors.white),
                              ),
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
    final bool hasThumbnail =
        thumbnailUrl != null && (item.kind == 'image' || item.kind == 'video');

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

    final Widget thumbnail = ColoredBox(
      color: scheme.surfaceContainerLow,
      child: Image.network(
        thumbnailUrl!(item.id),
        headers: imageHeaders,
        fit: BoxFit.contain,
        errorBuilder: (BuildContext context, Object error, StackTrace? stack) => Container(
          color: scheme.surfaceContainerHigh,
          alignment: Alignment.center,
          child: Icon(
            item.kind == 'video' ? Icons.movie_outlined : Icons.broken_image_outlined,
            color: scheme.onSurfaceVariant,
          ),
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
          child: Semantics(
            label: '视频',
            child: Container(
              padding: const EdgeInsets.all(9),
              decoration: BoxDecoration(
                color: Colors.black.withValues(alpha: 0.55),
                shape: BoxShape.circle,
                border: Border.all(
                  color: Colors.white.withValues(alpha: 0.22),
                  width: 0.8,
                ),
              ),
              child: const Icon(Icons.play_arrow, color: Colors.white, size: 24),
            ),
          ),
        ),
      ],
    );
  }
}
