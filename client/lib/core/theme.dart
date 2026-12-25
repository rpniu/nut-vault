import 'package:material_ui/material_ui.dart';

/// NutVault 的语义化扩展色板，统一管理玻璃层、成功态与各类文件标识色。
@immutable
class VaultColors extends ThemeExtension<VaultColors> {
  const VaultColors({
    required this.glassFill,
    required this.glassBorder,
    required this.sidebarBackground,
    required this.success,
    required this.warning,
    required this.folderTint,
    required this.imageTint,
    required this.videoTint,
    required this.pdfTint,
    required this.textTint,
    required this.archiveTint,
    required this.otherTint,
    required this.subtleCardShadow,
  });

  final Color glassFill;
  final Color glassBorder;
  final Color sidebarBackground;
  final Color success;
  final Color warning;
  final Color folderTint;
  final Color imageTint;
  final Color videoTint;
  final Color pdfTint;
  final Color textTint;
  final Color archiveTint;
  final Color otherTint;
  final Color subtleCardShadow;

  static const VaultColors light = VaultColors(
    glassFill: Color(0xCCFFFFFF),
    glassBorder: Color(0x1F000000),
    sidebarBackground: Color(0xFFF6F6FA),
    success: Color(0xFF146C2E),
    warning: Color(0xFF9A5700),
    folderTint: Color(0xFF005EC9),
    imageTint: Color(0xFFD42850),
    videoTint: Color(0xFF5E40D6),
    pdfTint: Color(0xFFC9281D),
    textTint: Color(0xFF0B6D6A),
    archiveTint: Color(0xFF9A5700),
    otherTint: Color(0xFF56565E),
    subtleCardShadow: Color(0x0A000000),
  );

  static const VaultColors dark = VaultColors(
    glassFill: Color(0xB81C1C1E),
    glassBorder: Color(0x28FFFFFF),
    sidebarBackground: Color(0xFF111113),
    success: Color(0xFF32D74B),
    warning: Color(0xFFFFB340),
    folderTint: Color(0xFF409CFF),
    imageTint: Color(0xFFFF6482),
    videoTint: Color(0xFFA28BFF),
    pdfTint: Color(0xFFFF6259),
    textTint: Color(0xFF4AD2CC),
    archiveTint: Color(0xFFFFB340),
    otherTint: Color(0xFF98989F),
    subtleCardShadow: Color(0x40000000),
  );

  Color colorForKind(String? kind, {bool isDir = false}) {
    if (isDir) return folderTint;
    switch (kind) {
      case 'image':
        return imageTint;
      case 'video':
        return videoTint;
      case 'pdf':
        return pdfTint;
      case 'text':
        return textTint;
      case 'archive':
        return archiveTint;
      default:
        return otherTint;
    }
  }

  @override
  VaultColors copyWith({
    Color? glassFill,
    Color? glassBorder,
    Color? sidebarBackground,
    Color? success,
    Color? warning,
    Color? folderTint,
    Color? imageTint,
    Color? videoTint,
    Color? pdfTint,
    Color? textTint,
    Color? archiveTint,
    Color? otherTint,
    Color? subtleCardShadow,
  }) {
    return VaultColors(
      glassFill: glassFill ?? this.glassFill,
      glassBorder: glassBorder ?? this.glassBorder,
      sidebarBackground: sidebarBackground ?? this.sidebarBackground,
      success: success ?? this.success,
      warning: warning ?? this.warning,
      folderTint: folderTint ?? this.folderTint,
      imageTint: imageTint ?? this.imageTint,
      videoTint: videoTint ?? this.videoTint,
      pdfTint: pdfTint ?? this.pdfTint,
      textTint: textTint ?? this.textTint,
      archiveTint: archiveTint ?? this.archiveTint,
      otherTint: otherTint ?? this.otherTint,
      subtleCardShadow: subtleCardShadow ?? this.subtleCardShadow,
    );
  }

  @override
  VaultColors lerp(ThemeExtension<VaultColors>? other, double t) {
    if (other is! VaultColors) return this;
    return VaultColors(
      glassFill: Color.lerp(glassFill, other.glassFill, t)!,
      glassBorder: Color.lerp(glassBorder, other.glassBorder, t)!,
      sidebarBackground: Color.lerp(sidebarBackground, other.sidebarBackground, t)!,
      success: Color.lerp(success, other.success, t)!,
      warning: Color.lerp(warning, other.warning, t)!,
      folderTint: Color.lerp(folderTint, other.folderTint, t)!,
      imageTint: Color.lerp(imageTint, other.imageTint, t)!,
      videoTint: Color.lerp(videoTint, other.videoTint, t)!,
      pdfTint: Color.lerp(pdfTint, other.pdfTint, t)!,
      textTint: Color.lerp(textTint, other.textTint, t)!,
      archiveTint: Color.lerp(archiveTint, other.archiveTint, t)!,
      otherTint: Color.lerp(otherTint, other.otherTint, t)!,
      subtleCardShadow: Color.lerp(subtleCardShadow, other.subtleCardShadow, t)!,
    );
  }
}

extension VaultColorsContext on BuildContext {
  VaultColors get vaultColors =>
      Theme.of(this).extension<VaultColors>() ??
      (Theme.of(this).brightness == Brightness.dark ? VaultColors.dark : VaultColors.light);
}

/// 应用的亮色与暗色主题。
///
/// 采用 Apple 分组表面层级（systemGroupedBackground / secondarySystemGroupedBackground）：
/// 亮色主强调色 #005EC9 在白底上 6.10:1、在浅蓝容器上 5.30:1、在 12% 胶囊底上 5.09:1，
/// 所有语义状态色在亮暗模式胶囊与正文中均达到 WCAG 4.5:1 以上。
ThemeData buildTheme(Brightness brightness) {
  final bool isDark = brightness == Brightness.dark;
  final VaultColors vault = isDark ? VaultColors.dark : VaultColors.light;

  final ColorScheme scheme = isDark
      ? const ColorScheme.dark(
          primary: Color(0xFF2997FF),
          onPrimary: Color(0xFF001C38),
          primaryContainer: Color(0xFF0D2E54),
          onPrimaryContainer: Color(0xFFB8DCFF),
          secondary: Color(0xFF64D2FF),
          onSecondary: Color(0xFF00202D),
          secondaryContainer: Color(0xFF1F2D3A),
          onSecondaryContainer: Color(0xFFD6EEFF),
          error: Color(0xFFFF453A),
          onError: Colors.white,
          surface: Color(0xFF000000),
          onSurface: Color(0xFFF5F5F7),
          onSurfaceVariant: Color(0xFFA1A1AA),
          surfaceContainerLowest: Color(0xFF1C1C1E),
          surfaceContainerLow: Color(0xFF161618),
          surfaceContainer: Color(0xFF1C1C1E),
          surfaceContainerHigh: Color(0xFF2C2C2E),
          surfaceContainerHighest: Color(0xFF3A3A3C),
          outline: Color(0xFF545458),
          outlineVariant: Color(0x28EBEBF5),
        )
      : const ColorScheme.light(
          primary: Color(0xFF005EC9),
          onPrimary: Colors.white,
          primaryContainer: Color(0xFFE5F0FF),
          onPrimaryContainer: Color(0xFF003B82),
          secondary: Color(0xFF006BA6),
          onSecondary: Colors.white,
          secondaryContainer: Color(0xFFE7F3FA),
          onSecondaryContainer: Color(0xFF0D3A54),
          error: Color(0xFFC40014),
          onError: Colors.white,
          surface: Color(0xFFF2F2F7),
          onSurface: Color(0xFF111113),
          onSurfaceVariant: Color(0xFF56565E),
          surfaceContainerLowest: Color(0xFFFFFFFF),
          surfaceContainerLow: Color(0xFFF9F9FB),
          surfaceContainer: Color(0xFFFFFFFF),
          surfaceContainerHigh: Color(0xFFE9E9EF),
          surfaceContainerHighest: Color(0xFFE0E0E6),
          outline: Color(0xFF8E8E93),
          outlineVariant: Color(0x213C3C43),
        );

  final TextTheme baseText = ThemeData(brightness: brightness).textTheme;
  final TextTheme textTheme = baseText.copyWith(
    headlineMedium: baseText.headlineMedium?.copyWith(
      fontWeight: FontWeight.w700,
      letterSpacing: -0.6,
      color: scheme.onSurface,
    ),
    headlineSmall: baseText.headlineSmall?.copyWith(
      fontWeight: FontWeight.w700,
      letterSpacing: -0.45,
      color: scheme.onSurface,
    ),
    titleLarge: baseText.titleLarge?.copyWith(
      fontWeight: FontWeight.w600,
      letterSpacing: -0.35,
      color: scheme.onSurface,
    ),
    titleMedium: baseText.titleMedium?.copyWith(
      fontWeight: FontWeight.w600,
      letterSpacing: -0.2,
      color: scheme.onSurface,
    ),
    titleSmall: baseText.titleSmall?.copyWith(
      fontWeight: FontWeight.w600,
      letterSpacing: -0.1,
      color: scheme.onSurface,
    ),
    bodyLarge: baseText.bodyLarge?.copyWith(
      letterSpacing: -0.1,
      color: scheme.onSurface,
    ),
    bodyMedium: baseText.bodyMedium?.copyWith(
      color: scheme.onSurface,
    ),
    bodySmall: baseText.bodySmall?.copyWith(
      color: scheme.onSurfaceVariant,
    ),
    labelLarge: baseText.labelLarge?.copyWith(
      fontWeight: FontWeight.w600,
    ),
  );

  return ThemeData(
    useMaterial3: true,
    colorScheme: scheme,
    textTheme: textTheme,
    scaffoldBackgroundColor: scheme.surface,
    extensions: <ThemeExtension<dynamic>>[vault],
    appBarTheme: AppBarTheme(
      centerTitle: false,
      backgroundColor: Colors.transparent,
      surfaceTintColor: Colors.transparent,
      foregroundColor: scheme.onSurface,
      elevation: 0,
      scrolledUnderElevation: 0,
      titleTextStyle: textTheme.titleMedium?.copyWith(fontSize: 17),
    ),
    dividerTheme: DividerThemeData(
      color: scheme.outlineVariant,
      thickness: 0.5,
      space: 1,
    ),
    cardTheme: CardThemeData(
      color: scheme.surfaceContainerLowest,
      surfaceTintColor: Colors.transparent,
      elevation: 0,
      margin: EdgeInsets.zero,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
        side: isDark
            ? BorderSide(color: scheme.outlineVariant, width: 0.6)
            : BorderSide.none,
      ),
    ),
    inputDecorationTheme: InputDecorationTheme(
      filled: true,
      fillColor: isDark ? const Color(0xFF2C2C2E) : const Color(0xFFEBEBF0),
      contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 13),
      border: OutlineInputBorder(
        borderRadius: BorderRadius.circular(12),
        borderSide: BorderSide.none,
      ),
      enabledBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(12),
        borderSide: BorderSide.none,
      ),
      focusedBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(12),
        borderSide: BorderSide(color: scheme.primary, width: 1.5),
      ),
      errorBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(12),
        borderSide: BorderSide(color: scheme.error, width: 1.2),
      ),
      isDense: true,
    ),
    filledButtonTheme: FilledButtonThemeData(
      style: FilledButton.styleFrom(
        minimumSize: const Size(0, 44),
        padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
        elevation: 0,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
        textStyle: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600, letterSpacing: -0.1),
      ),
    ),
    outlinedButtonTheme: OutlinedButtonThemeData(
      style: OutlinedButton.styleFrom(
        minimumSize: const Size(0, 44),
        padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 12),
        side: BorderSide(color: scheme.outlineVariant, width: 1),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
        textStyle: const TextStyle(fontSize: 15, fontWeight: FontWeight.w500, letterSpacing: -0.1),
      ),
    ),
    textButtonTheme: TextButtonThemeData(
      style: TextButton.styleFrom(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
        textStyle: const TextStyle(fontSize: 14, fontWeight: FontWeight.w500),
      ),
    ),
    popupMenuTheme: PopupMenuThemeData(
      color: scheme.surfaceContainerLowest,
      surfaceTintColor: Colors.transparent,
      elevation: 8,
      shadowColor: Colors.black.withValues(alpha: isDark ? 0.5 : 0.14),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
        side: BorderSide(color: scheme.outlineVariant, width: 0.8),
      ),
    ),
    dialogTheme: DialogThemeData(
      backgroundColor: scheme.surfaceContainerLowest,
      surfaceTintColor: Colors.transparent,
      elevation: 16,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(22),
        side: BorderSide(color: scheme.outlineVariant, width: 0.8),
      ),
    ),
    bottomSheetTheme: BottomSheetThemeData(
      backgroundColor: scheme.surfaceContainerLowest,
      surfaceTintColor: Colors.transparent,
      dragHandleColor: scheme.onSurfaceVariant.withValues(alpha: 0.35),
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
    ),
    snackBarTheme: SnackBarThemeData(
      behavior: SnackBarBehavior.floating,
      insetPadding: const EdgeInsets.symmetric(horizontal: 28, vertical: 12),
      backgroundColor: isDark ? const Color(0xFF2C2C2E) : const Color(0xFF1C1C1E),
      contentTextStyle: const TextStyle(color: Color(0xFFF5F5F7), fontSize: 12.5),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
      elevation: 4,
    ),
    segmentedButtonTheme: SegmentedButtonThemeData(
      style: ButtonStyle(
        shape: WidgetStatePropertyAll<OutlinedBorder>(
          RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
        ),
        side: WidgetStatePropertyAll<BorderSide>(
          BorderSide(color: scheme.outlineVariant, width: 0.8),
        ),
      ),
    ),
    chipTheme: ChipThemeData(
      backgroundColor: scheme.surfaceContainerLowest,
      side: BorderSide(color: scheme.outlineVariant, width: 0.8),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(999)),
      labelStyle: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w500, color: scheme.onSurface),
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
    ),
  );
}
