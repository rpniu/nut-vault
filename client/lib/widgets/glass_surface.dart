import 'dart:ui';

import 'package:material_ui/material_ui.dart';

import '../core/theme.dart';

/// 功能层的半透明毛玻璃容器（遵循 Liquid Glass 分层原则）。
///
/// 仅用于悬浮在内容之上的导航栏、工具栏、胶囊控制条与弹窗头部；
/// 内容列表、卡片与设置分组必须使用不透明语义表面，避免玻璃叠玻璃造成层级混乱。
/// 开启高对比度无障碍模式时自动回退为不透明表面与清晰描边。
class GlassSurface extends StatelessWidget {
  const GlassSurface({
    super.key,
    required this.child,
    this.borderRadius = BorderRadius.zero,
    this.border,
    this.padding,
    this.blurSigma = 24,
    this.darkOverlay = false,
  });

  final Widget child;
  final BorderRadius borderRadius;
  final BoxBorder? border;
  final EdgeInsetsGeometry? padding;
  final double blurSigma;

  /// 用于图片与视频预览等深色媒体画布上的悬浮控制条。
  final bool darkOverlay;

  @override
  Widget build(BuildContext context) {
    final bool highContrast = MediaQuery.maybeOf(context)?.highContrast ?? false;
    final VaultColors vault = context.vaultColors;

    final Color fill;
    final BoxBorder effectiveBorder;
    if (darkOverlay) {
      fill = highContrast
          ? const Color(0xF0161618)
          : const Color(0xB818181B);
      effectiveBorder = border ??
          Border.all(
            color: Colors.white.withValues(alpha: highContrast ? 0.36 : 0.16),
            width: 0.8,
          );
    } else {
      final bool isDark = Theme.of(context).brightness == Brightness.dark;
      fill = highContrast
          ? Theme.of(context).colorScheme.surfaceContainerLowest
          : vault.glassFill;
      effectiveBorder = border ??
          Border.all(
            color: highContrast
                ? Theme.of(context).colorScheme.outline
                : (isDark ? const Color(0x28FFFFFF) : const Color(0x99FFFFFF)),
            width: 0.8,
          );
    }

    final Widget body = Container(
      padding: padding,
      decoration: BoxDecoration(
        color: fill,
        borderRadius: borderRadius,
        border: effectiveBorder,
      ),
      child: child,
    );

    if (highContrast || blurSigma <= 0) {
      return ClipRRect(
        borderRadius: borderRadius,
        child: body,
      );
    }

    return ClipRRect(
      borderRadius: borderRadius,
      child: BackdropFilter(
        filter: ImageFilter.blur(sigmaX: blurSigma, sigmaY: blurSigma),
        child: body,
      ),
    );
  }
}

/// 统一的圆角图标底托（squircle 风格），用于文件类型、品牌徽章与空状态。
class SquircleIconBadge extends StatelessWidget {
  const SquircleIconBadge({
    super.key,
    required this.icon,
    required this.color,
    this.size = 36,
    this.iconSize = 20,
    this.filled = false,
  });

  final IconData icon;
  final Color color;
  final double size;
  final double iconSize;
  final bool filled;

  @override
  Widget build(BuildContext context) {
    final double radius = size * 0.28;
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        color: filled ? color : color.withValues(alpha: 0.13),
        borderRadius: BorderRadius.circular(radius),
      ),
      alignment: Alignment.center,
      child: Icon(
        icon,
        size: iconSize,
        color: filled ? Colors.white : color,
      ),
    );
  }
}

/// 柔和的状态胶囊徽章（用于连接状态、加密标识、项目计数等）。
class StatusPill extends StatelessWidget {
  const StatusPill({
    super.key,
    required this.label,
    required this.color,
    this.icon,
  });

  final String label;
  final Color color;
  final IconData? icon;

  @override
  Widget build(BuildContext context) {
    final bool isDark = Theme.of(context).brightness == Brightness.dark;
    // 暗色模式对胶囊文字略微提亮（避免红/蓝在深底偏暗不足 4.5:1），亮色模式维持校准后的语义深色。
    final Color foreground = isDark
        ? Color.lerp(color, Colors.white, 0.22)!
        : color;
    final Color background = color.withValues(alpha: isDark ? 0.14 : 0.12);

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3.5),
      decoration: BoxDecoration(
        color: background,
        borderRadius: BorderRadius.circular(999),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          if (icon != null) ...<Widget>[
            Icon(icon, size: 12, color: foreground),
            const SizedBox(width: 4),
          ],
          Flexible(
            child: Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w600,
                color: foreground,
                height: 1.2,
                fontFeatures: const <FontFeature>[FontFeature.tabularFigures()],
              ),
            ),
          ),
        ],
      ),
    );
  }
}
