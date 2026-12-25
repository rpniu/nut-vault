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

    MediaQuery.paddingOf(context);
    final Widget card = ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 268),
      child: Material(
        color: Colors.transparent,
        child: GlassSurface(
          borderRadius: BorderRadius.circular(14),
          border: Border.all(
            color: hasError
                ? scheme.error.withValues(alpha: 0.45)
                : scheme.outlineVariant.withValues(alpha: 0.9),
            width: 0.8,
          ),
          padding: const EdgeInsets.fromLTRB(10, 8, 6, 8),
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
                    size: 24,
                    iconSize: 14,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: <Widget>[
                        Text(
                          state.downloading
                              ? '正在下载更新…'
                              : hasSaved
                                  ? '更新包已保存'
                                  : hasError
                                      ? '更新失败'
                                      : '新版本 v${state.result!.release.version}',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600),
                        ),
                        if (state.downloading)
                          Text(
                            state.progress == 0
                                ? '正在连接…'
                                : '${(state.progress * 100).toStringAsFixed(0)}%',
                            style: TextStyle(
                              fontSize: 11,
                              color: scheme.onSurfaceVariant,
                              fontFeatures: const <FontFeature>[FontFeature.tabularFigures()],
                            ),
                          )
                        else if (hasSaved && state.savedPath != null)
                          Text(
                            state.savedPath!,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(fontSize: 11, color: scheme.onSurfaceVariant),
                          )
                        else if (hasError && state.message != null)
                          Text(
                            state.message!,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(fontSize: 11, color: scheme.error),
                          )
                        else if (hasNewVersion && state.result!.asset != null)
                          Text(
                            state.result!.asset!.name,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(fontSize: 11, color: scheme.onSurfaceVariant),
                          ),
                      ],
                    ),
                  ),
                  Semantics(
                    label: '关闭提示',
                    button: true,
                    child: IconButton(
                      icon: const Icon(Icons.close_rounded, size: 15),
                      padding: EdgeInsets.zero,
                      constraints: const BoxConstraints(minWidth: 28, minHeight: 28),
                      onPressed: controller.dismissBanner,
                    ),
                  ),
                ],
              ),
              if (state.downloading) ...<Widget>[
                const SizedBox(height: 6),
                ClipRRect(
                  borderRadius: BorderRadius.circular(999),
                  child: LinearProgressIndicator(
                    minHeight: 3,
                    value: state.progress == 0 ? null : state.progress,
                  ),
                ),
                const SizedBox(height: 4),
                Align(
                  alignment: Alignment.centerRight,
                  child: TextButton(
                    style: TextButton.styleFrom(
                      minimumSize: const Size(0, 28),
                      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      textStyle: const TextStyle(fontSize: 11.5),
                    ),
                    onPressed: controller.cancelDownload,
                    child: const Text('取消下载'),
                  ),
                ),
              ] else if (hasSaved) ...<Widget>[
                const SizedBox(height: 6),
                Row(
                  mainAxisAlignment: MainAxisAlignment.end,
                  children: <Widget>[
                    FilledButton.icon(
                      style: FilledButton.styleFrom(
                        minimumSize: const Size(0, 28),
                        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                        textStyle: const TextStyle(fontSize: 11.5, fontWeight: FontWeight.w600),
                      ),
                      onPressed: () => controller.openSavedLocation(),
                      icon: const Icon(Icons.folder_open_rounded, size: 14),
                      label: const Text('打开'),
                    ),
                  ],
                ),
              ] else if (hasNewVersion) ...<Widget>[
                const SizedBox(height: 6),
                Row(
                  mainAxisAlignment: MainAxisAlignment.end,
                  children: <Widget>[
                    TextButton(
                      style: TextButton.styleFrom(
                        minimumSize: const Size(0, 28),
                        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                        textStyle: const TextStyle(fontSize: 11.5),
                      ),
                      onPressed: () => controller.ignoreVersion(state.result!.release.version),
                      child: const Text('忽略'),
                    ),
                    if (state.result!.asset != null) ...<Widget>[
                      const SizedBox(width: 4),
                      FilledButton.icon(
                        style: FilledButton.styleFrom(
                          minimumSize: const Size(0, 28),
                          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                          textStyle: const TextStyle(fontSize: 11.5, fontWeight: FontWeight.w600),
                        ),
                        onPressed: controller.startDownload,
                        icon: const Icon(Icons.download_rounded, size: 14),
                        label: const Text('更新'),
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

    return Positioned.fill(
      child: SafeArea(
        child: Center(
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: card,
          ),
        ),
      ),
    );
  }
}
