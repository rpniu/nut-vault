import 'dart:async';

import 'package:material_ui/material_ui.dart';

OverlayEntry? _activeTipEntry;
Timer? _activeTipTimer;

/// 显示不扰动原页面布局的紧凑提示小弹窗。
///
/// 通过 [Overlay] 绘制在顶层并忽略指针事件，避免 `SnackBar` 在 `Scaffold` 中
/// 顶起 `FloatingActionButton` 或改变原有界面结构展示。
void showTipPopup(
  BuildContext context,
  String message, {
  bool isError = false,
  Duration duration = const Duration(milliseconds: 2400),
}) {
  final OverlayState? overlay = Overlay.maybeOf(context);
  if (overlay == null) return;

  _activeTipTimer?.cancel();
  _activeTipEntry?.remove();
  _activeTipEntry = null;

  final ColorScheme scheme = Theme.of(context).colorScheme;
  final bool isDark = Theme.of(context).brightness == Brightness.dark;
  final Color bgColor = isError
      ? scheme.errorContainer
      : (isDark ? const Color(0xEE2C2C2E) : const Color(0xEE1C1C1E));
  final Color fgColor = isError ? scheme.onErrorContainer : const Color(0xFFF5F5F7);

  final OverlayEntry entry = OverlayEntry(
    builder: (BuildContext ctx) {
      final EdgeInsets safe = MediaQuery.paddingOf(ctx);
      return Positioned(
        left: 24,
        right: 24,
        bottom: safe.bottom + 28,
        child: IgnorePointer(
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 280),
              child: Material(
                color: Colors.transparent,
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 9),
                  decoration: BoxDecoration(
                    color: bgColor,
                    borderRadius: BorderRadius.circular(12),
                    boxShadow: <BoxShadow>[
                      BoxShadow(
                        color: Colors.black.withValues(alpha: isDark ? 0.35 : 0.16),
                        blurRadius: 12,
                        offset: const Offset(0, 4),
                      ),
                    ],
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: <Widget>[
                      if (isError) ...<Widget>[
                        Icon(Icons.error_outline_rounded, size: 15, color: fgColor),
                        const SizedBox(width: 6),
                      ],
                      Flexible(
                        child: Text(
                          message,
                          textAlign: TextAlign.center,
                          maxLines: 3,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: fgColor,
                            fontSize: 12.5,
                            fontWeight: FontWeight.w500,
                            height: 1.35,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      );
    },
  );

  _activeTipEntry = entry;
  overlay.insert(entry);
  _activeTipTimer = Timer(duration, () {
    if (_activeTipEntry == entry) {
      entry.remove();
      _activeTipEntry = null;
    }
  });
}
