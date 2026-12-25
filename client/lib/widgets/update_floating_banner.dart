import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../core/theme.dart';
import '../services/update_providers.dart';
import 'glass_surface.dart';

/// 全局悬浮更新提示条：覆盖在路由之上但不拦截页面其余区域的点击，
/// 用于展示新版本提醒、后台下载进度以及下载完成后的「一键打开」引导。
class UpdateFloatingBanner extends ConsumerWidget {
  const UpdateFloatingBanner({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final UpdateState state = ref.watch(updateControllerProvider);
    final UpdateController controller = ref.read(updateControllerProvider.notifier);

    if (!state.bannerVisible) return const SizedBox.shrink();

    final bool hasNewVersion =
        !state.downloading && state.savedPath == null && !state.error && state.result?.hasUpdate == true;
    final bool hasSaved = !state.downloading && state.savedPath != null;
    final bool hasError = !state.downloading && state.error && state.message != null;

    if (!state.downloading && !hasNewVersion && !hasSaved && !hasError) {
      return const SizedBox.shrink();
    }

    final ColorScheme scheme = Theme.of(context).colorScheme;
    final VaultColors vault = context.vaultColors;
    final bool wide = MediaQuery.sizeOf(context).width >= 720;

    final EdgeInsets safe = MediaQuery.paddingOf(context);
    final Widget card = ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 360),
      child: Material(
        color: Colors.transparent,
        child: GlassSurface(
          borderRadius: BorderRadius.circular(16),
          border: Border.all(
            color: hasError
                ? scheme.error.withValues(alpha: 0.45)
                : scheme.outlineVariant.withValues(alpha: 0.9),
            width: 0.9,
          ),
          padding: const EdgeInsets.fromLTRB(14, 12, 10, 12),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Row(
                  children: <Widget>[
                    SquircleIconBadge(
                      icon: state.downloading
                          ? Icons.downloading_rounded
                          : hasSaved
                              ? Icons.check_circle_rounded
                              : hasError
                                  ? Icons.error_outline_rounded
                                  : Icons.system_update_rounded,
                      color: hasSaved
                          ? vault.success
                          : hasError
                              ? scheme.error
                              : scheme.primary,
                      size: 30,
                      iconSize: 16,
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: <Widget>[
                          Text(
                            state.downloading
                                ? '正在后台下载更新…'
                                : hasSaved
                                    ? '更新包已保存'
                                    : hasError
                                        ? '更新失败'
                                        : '发现新版本 v${state.result!.release.version}',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(fontSize: 13.5, fontWeight: FontWeight.w600),
                          ),
                          if (state.downloading)
                            Text(
                              state.progress == 0
                                  ? '正在连接…'
                                  : '${(state.progress * 100).toStringAsFixed(0)}% · 不影响正常使用',
                              style: TextStyle(
                                fontSize: 12,
                                color: scheme.onSurfaceVariant,
                                fontFeatures: const <FontFeature>[FontFeature.tabularFigures()],
                              ),
                            )
                          else if (hasSaved && state.savedPath != null)
                            Text(
                              state.savedPath!,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant),
                            )
                          else if (hasError && state.message != null)
                            Text(
                              state.message!,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(fontSize: 12, color: scheme.error),
                            )
                          else if (hasNewVersion && state.result!.asset != null)
                            Text(
                              state.result!.asset!.name,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant),
                            ),
                        ],
                      ),
                    ),
                    Semantics(
                      label: '关闭提示',
                      button: true,
                      child: IconButton(
                        icon: const Icon(Icons.close_rounded, size: 17),
                        constraints: const BoxConstraints(minWidth: 44, minHeight: 44),
                        onPressed: controller.dismissBanner,
                      ),
                    ),
                  ],
                ),
                if (state.downloading) ...<Widget>[
                  const SizedBox(height: 10),
                  ClipRRect(
                    borderRadius: BorderRadius.circular(999),
                    child: LinearProgressIndicator(
                      minHeight: 4,
                      value: state.progress == 0 ? null : state.progress,
                    ),
                  ),
                  const SizedBox(height: 6),
                  Align(
                    alignment: Alignment.centerRight,
                    child: TextButton(
                      style: TextButton.styleFrom(
                        minimumSize: const Size(0, 40),
                        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                      ),
                      onPressed: controller.cancelDownload,
                      child: const Text('取消下载'),
                    ),
                  ),
                ] else if (hasSaved) ...<Widget>[
                  const SizedBox(height: 10),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.end,
                    children: <Widget>[
                      FilledButton.icon(
                        style: FilledButton.styleFrom(
                          minimumSize: const Size(0, 40),
                          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
                          textStyle: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600),
                        ),
                        onPressed: () => controller.openSavedLocation(),
                        icon: const Icon(Icons.folder_open_rounded, size: 16),
                        label: const Text('一键打开'),
                      ),
                    ],
                  ),
                ] else if (hasNewVersion) ...<Widget>[
                  const SizedBox(height: 10),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.end,
                    children: <Widget>[
                      TextButton(
                        style: TextButton.styleFrom(
                          minimumSize: const Size(0, 40),
                          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                        ),
                        onPressed: () => controller.ignoreVersion(state.result!.release.version),
                        child: const Text('忽略此版本'),
                      ),
                      if (state.result!.asset != null) ...<Widget>[
                        const SizedBox(width: 6),
                        FilledButton.icon(
                          style: FilledButton.styleFrom(
                            minimumSize: const Size(0, 40),
                            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
                            textStyle: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600),
                          ),
                          onPressed: controller.startDownload,
                          icon: const Icon(Icons.download_rounded, size: 16),
                          label: const Text('下载更新'),
                        ),
                      ],
                    ],
                  ),
                ],
              ],
            ),
          ),
      ),
    );

    return Positioned(
      right: safe.right + 16,
      left: wide ? null : safe.left + 16,
      bottom: safe.bottom + 16,
      child: card,
    );
  }
}
