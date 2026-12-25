import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core/theme.dart';
import '../format/display.dart';
import '../models/upload_task.dart';
import '../services/upload_service.dart';
import 'glass_surface.dart';

/// 上传队列面板：展示每个文件的独立进度，可取消、可重试（决策 69）。
class UploadPanel extends ConsumerWidget {
  const UploadPanel({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final List<UploadTask> tasks = ref.watch(uploadQueueProvider);
    final UploadQueue queue = ref.read(uploadQueueProvider.notifier);
    final ThemeData theme = Theme.of(context);
    final ColorScheme scheme = theme.colorScheme;

    final int running = tasks.where((UploadTask task) => !task.state.isTerminal).length;
    final int finished = tasks.length - running;

    return SafeArea(
      child: ConstrainedBox(
        constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(context).height * 0.72),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 4, 16, 12),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Row(
                children: <Widget>[
                  Text('上传队列', style: theme.textTheme.titleMedium?.copyWith(fontSize: 18)),
                  const SizedBox(width: 8),
                  if (tasks.isNotEmpty)
                    StatusPill(
                      label: running > 0 ? '$running 进行中' : '$finished 已结束',
                      color: running > 0 ? scheme.primary : context.vaultColors.success,
                    ),
                  const Spacer(),
                  if (finished > 0)
                    TextButton(
                      onPressed: queue.clearFinished,
                      child: const Text('清空已完成'),
                    ),
                ],
              ),
              const SizedBox(height: 8),
              if (tasks.isEmpty)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 40),
                  child: Center(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: <Widget>[
                        SquircleIconBadge(
                          icon: Icons.cloud_done_rounded,
                          color: scheme.onSurfaceVariant,
                          size: 52,
                          iconSize: 26,
                        ),
                        const SizedBox(height: 12),
                        Text(
                          '暂无上传任务',
                          style: theme.textTheme.bodyMedium?.copyWith(
                            color: scheme.onSurfaceVariant,
                          ),
                        ),
                      ],
                    ),
                  ),
                )
              else
                Flexible(
                  child: Container(
                    decoration: BoxDecoration(
                      color: scheme.surfaceContainerLow,
                      borderRadius: BorderRadius.circular(16),
                      border: Border.all(color: scheme.outlineVariant, width: 0.8),
                    ),
                    clipBehavior: Clip.antiAlias,
                    child: ListView.separated(
                      shrinkWrap: true,
                      itemCount: tasks.length,
                      separatorBuilder: (BuildContext context, int index) => Padding(
                        padding: const EdgeInsets.only(left: 56),
                        child: Divider(height: 0.8, thickness: 0.8, color: scheme.outlineVariant),
                      ),
                      itemBuilder: (BuildContext context, int index) {
                        return _TaskRow(task: tasks[index]);
                      },
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

class _TaskRow extends ConsumerWidget {
  const _TaskRow({required this.task});

  final UploadTask task;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final UploadQueue queue = ref.read(uploadQueueProvider.notifier);
    final ThemeData theme = Theme.of(context);
    final ColorScheme scheme = theme.colorScheme;
    final VaultColors vault = context.vaultColors;

    final bool failed = task.state == UploadState.failed;
    final bool canceled = task.state == UploadState.canceled;
    final bool done = task.state == UploadState.done;

    final Color badgeColor = failed
        ? scheme.error
        : done
            ? vault.success
            : canceled
                ? scheme.onSurfaceVariant
                : scheme.primary;

    final IconData badgeIcon = done
        ? (task.duplicate ? Icons.content_copy_rounded : Icons.check_circle_rounded)
        : failed
            ? Icons.error_rounded
            : canceled
                ? Icons.cancel_rounded
                : Icons.upload_file_rounded;

    final String subtitle = switch (task.state) {
      UploadState.failed => task.error ?? '失败',
      UploadState.canceled => '已取消',
      UploadState.done => task.doneHint,
      _ => '${formatBytes(task.uploadedBytes)} / ${formatBytes(task.size)}'
          '${task.retries > 0 ? ' · 重试 ${task.retries} 次' : ''}',
    };

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 11),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: <Widget>[
          SquircleIconBadge(
            icon: badgeIcon,
            color: badgeColor,
            size: 34,
            iconSize: 18,
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Row(
                  children: <Widget>[
                    Expanded(
                      child: Text(
                        task.name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(fontSize: 13.5, fontWeight: FontWeight.w500),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Text(
                      task.state.label,
                      style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w600, color: badgeColor),
                    ),
                  ],
                ),
                const SizedBox(height: 3),
                Text(
                  subtitle,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 12,
                    color: failed ? scheme.error : scheme.onSurfaceVariant,
                    fontFeatures: const <FontFeature>[FontFeature.tabularFigures()],
                  ),
                ),
                if (!task.state.isTerminal) ...<Widget>[
                  const SizedBox(height: 6),
                  ClipRRect(
                    borderRadius: BorderRadius.circular(999),
                    child: LinearProgressIndicator(
                      value: task.progress == 0 ? null : task.progress,
                      minHeight: 4,
                    ),
                  ),
                ],
              ],
            ),
          ),
          const SizedBox(width: 4),
          if (!task.state.isTerminal)
            IconButton(
              icon: const Icon(Icons.close_rounded, size: 18),
              tooltip: '取消',
              constraints: const BoxConstraints(minWidth: 44, minHeight: 44),
              onPressed: () => queue.cancel(task.id),
            )
          else if (failed || canceled)
            IconButton(
              icon: const Icon(Icons.refresh_rounded, size: 18),
              tooltip: '重试',
              constraints: const BoxConstraints(minWidth: 44, minHeight: 44),
              onPressed: () => queue.retry(task.id),
            )
          else
            IconButton(
              icon: const Icon(Icons.clear_rounded, size: 18),
              tooltip: '从列表移除',
              constraints: const BoxConstraints(minWidth: 44, minHeight: 44),
              onPressed: () => queue.remove(task.id),
            ),
        ],
      ),
    );
  }
}
