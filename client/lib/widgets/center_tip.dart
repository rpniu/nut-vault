import 'dart:async';
import 'dart:ui';

import 'package:material_ui/material_ui.dart';

/// 居中提示的语义类型，决定默认图标与点缀色。
enum CenterTipType {
  info,
  success,
  warning,
  error,
}

OverlayEntry? _activeCenterTipEntry;
Timer? _activeCenterTipTimer;

/// 整体居中展示的轻量 HUD 提示卡片。
///
/// 亮色模式采用纯净白底与轻盈柔影，暗色模式切换为暖石墨深底，仅以线框图标
/// 承载语义色、正文保持中性高对比，避免彩色描边与彩色文字叠撞。
/// 高对比度无障碍模式下自动关闭模糊并回退为不透明表面。
class CenterTip extends StatelessWidget {
  const CenterTip({
    super.key,
    required this.message,
    this.type = CenterTipType.info,
    this.icon,
    this.maxWidth = 248,
    this.minWidth = 128,
  });

  final String message;
  final CenterTipType type;
  final IconData? icon;
  final double maxWidth;
  final double minWidth;

  @override
  Widget build(BuildContext context) {
    final bool isDark = Theme.of(context).brightness == Brightness.dark;
    final bool highContrast = MediaQuery.maybeOf(context)?.highContrast ?? false;

    final Color background = highContrast
        ? (isDark ? const Color(0xFF141416) : Colors.white)
        : (isDark ? const Color(0xE82C2C2E) : const Color(0xF5FFFFFF));
    final Color borderColor = highContrast
        ? (isDark ? Colors.white.withValues(alpha: 0.55) : const Color(0x66000000))
        : (isDark ? Colors.white.withValues(alpha: 0.16) : const Color(0x14000000));
    final Color textColor = isDark ? const Color(0xFFF5F5F7) : const Color(0xFF1C1C1E);

    // 四个默认图标统一为线框轮廓与相同视觉重量，亮暗底各自校准语义色相。
    final (IconData defaultIcon, Color accentColor) = switch (type) {
      CenterTipType.success => (
          Icons.check_circle_outline_rounded,
          isDark ? const Color(0xFF32D74B) : const Color(0xFF248A3D),
        ),
      CenterTipType.warning => (
          Icons.warning_amber_rounded,
          isDark ? const Color(0xFFFFB340) : const Color(0xFFB26B00),
        ),
      CenterTipType.error => (
          Icons.error_outline_rounded,
          isDark ? const Color(0xFFFF453A) : const Color(0xFFD70015),
        ),
      CenterTipType.info => (
          Icons.info_outline_rounded,
          isDark ? const Color(0xFF64D2FF) : const Color(0xFF005EC9),
        ),
    };

    const BorderRadius radius = BorderRadius.all(Radius.circular(18));

    final Widget surface = Container(
      // 底部略收紧，使图标与文字的视觉重心稳稳落在卡片中央偏上。
      padding: const EdgeInsets.fromLTRB(22, 18, 22, 16),
      decoration: BoxDecoration(
        color: background,
        borderRadius: radius,
        border: Border.all(
          color: borderColor,
          width: highContrast ? 1.0 : (isDark ? 0.6 : 0.8),
        ),
      ),
      child: Semantics(
        liveRegion: true,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.center,
          children: <Widget>[
            Icon(
              icon ?? defaultIcon,
              size: 30,
              color: accentColor,
            ),
            const SizedBox(height: 10),
            Text(
              message,
              textAlign: TextAlign.center,
              maxLines: 4,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 13.5,
                fontWeight: FontWeight.w500,
                color: textColor,
                height: 1.38,
                letterSpacing: 0.1,
                fontFeatures: const <FontFeature>[FontFeature.tabularFigures()],
              ),
            ),
          ],
        ),
      ),
    );

    return ConstrainedBox(
      constraints: BoxConstraints(minWidth: minWidth, maxWidth: maxWidth),
      child: DecoratedBox(
        decoration: BoxDecoration(
          borderRadius: radius,
          boxShadow: <BoxShadow>[
            BoxShadow(
              color: Colors.black.withValues(alpha: isDark ? 0.55 : 0.08),
              blurRadius: 28,
              offset: const Offset(0, 10),
            ),
            BoxShadow(
              color: Colors.black.withValues(alpha: isDark ? 0.30 : 0.04),
              blurRadius: 6,
              offset: const Offset(0, 2),
            ),
          ],
        ),
        child: Material(
          color: Colors.transparent,
          child: ClipRRect(
            borderRadius: radius,
            child: highContrast
                ? surface
                : BackdropFilter(
                    filter: ImageFilter.blur(sigmaX: 24, sigmaY: 24),
                    child: surface,
                  ),
          ),
        ),
      ),
    );
  }
}

/// 在顶层正中央显示定时消失的居中提示浮层。
///
/// 使用 [Overlay] 绘制并忽略指针事件，不改变原页面布局也不阻挡交互；
/// 重复调用会取消上一次定时器并替换旧浮层。若调用方可能立即跳转并销毁测试环境，
/// 应在页面清理时机配合 [dismissCenterTip] 收起。
void showCenterTip(
  BuildContext context,
  String message, {
  CenterTipType type = CenterTipType.info,
  IconData? icon,
  Duration duration = const Duration(milliseconds: 2200),
}) {
  final OverlayState? overlay = Overlay.maybeOf(context);
  if (overlay == null) return;

  dismissCenterTip();

  final OverlayEntry entry = OverlayEntry(
    builder: (BuildContext ctx) {
      // 随软键盘高度内缩，确保提示居中于当前可见区域而非被键盘遮挡。
      final double bottomInset = MediaQuery.viewInsetsOf(ctx).bottom;
      return Positioned.fill(
        bottom: bottomInset,
        child: IgnorePointer(
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 24),
            child: Center(
              child: _CenterTipAnimated(
                child: CenterTip(
                  message: message,
                  type: type,
                  icon: icon,
                ),
              ),
            ),
          ),
        ),
      );
    },
  );

  _activeCenterTipEntry = entry;
  overlay.insert(entry);
  _activeCenterTipTimer = Timer(duration, () {
    if (_activeCenterTipEntry == entry) {
      dismissCenterTip();
    }
  });
}

/// 立即移除当前通过 [showCenterTip] 弹出的居中提示浮层。
void dismissCenterTip() {
  _activeCenterTipTimer?.cancel();
  _activeCenterTipTimer = null;
  _activeCenterTipEntry?.remove();
  _activeCenterTipEntry = null;
}

class _CenterTipAnimated extends StatefulWidget {
  const _CenterTipAnimated({required this.child});

  final Widget child;

  @override
  State<_CenterTipAnimated> createState() => _CenterTipAnimatedState();
}

class _CenterTipAnimatedState extends State<_CenterTipAnimated> {
  bool _visible = false;

  @override
  void initState() {
    super.initState();
    // 下一帧触发过渡，保证首次挂载时淡入与轻缩放动画能正常播放。
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      setState(() => _visible = true);
    });
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedOpacity(
      opacity: _visible ? 1 : 0,
      duration: const Duration(milliseconds: 180),
      curve: Curves.easeOutCubic,
      child: AnimatedScale(
        scale: _visible ? 1 : 0.92,
        duration: const Duration(milliseconds: 200),
        curve: Curves.easeOutCubic,
        child: widget.child,
      ),
    );
  }
}
