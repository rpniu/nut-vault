import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../format/display.dart';
import '../models/upload_task.dart';
import '../services/upload_service.dart';

/// 上传队列面板：展示每个文件的独立进度，可取消、可重试（决策 69）。
class UploadPanel extends ConsumerWidget {
  const UploadPanel({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final List<UploadTask> tasks = ref.watch(uploadQueueProvider);
    final UploadQueue queue = ref.read(uploadQueueProvider.notifier);
    final ThemeData theme = Theme.of(context);

    final int running = tasks.where((UploadTask task) => !task.state.isTerminal).length;
    final int finished = tasks.length - running;

    return SafeArea(
      child: ConstrainedBox(
        constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(context).height * 0.7),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Row(
                children: <Widget>[
                  Text('上传队列', style: theme.textTheme.titleMedium),
                  const SizedBox(width: 8),
                  if (tasks.isNotEmpty)
                    Text(
                      running > 0 ? '$running 进行中 · $finished 已结束' : '$finished 个已结束',
                      style: theme.textTheme.bodySmall,
                    ),
                  const Spacer(),
                  if (finished > 0)
                    TextButton(
                      onPressed: queue.clearFinished,
                      child: const Text('清空已完成'),
                    ),
                ],
              ),
              const SizedBox(height: 4),
              if (tasks.isEmpty)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 32),
                  child: Center(
                    child: Text(
                      '暂无上传任务',
                      style: theme.textTheme.bodyMedium?.copyWith(
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ),
                )
              else
                Flexible(
                  child: ListView.separated(
                    shrinkWrap: true,
                    itemCount: tasks.length,
                    separatorBuilder: (BuildContext context, int index) => const Divider(height: 1),
                    itemBuilder: (BuildContext context, int index) {
                      return _TaskRow(task: tasks[index]);
                    },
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

    final bool failed = task.state == UploadState.failed;
    final bool canceled = task.state == UploadState.canceled;
    final bool done = task.state == UploadState.done;

    final String subtitle = switch (task.state) {
      UploadState.failed => task.error ?? '失败',
      UploadState.canceled => '已取消',
      UploadState.done => task.doneHint,
      _ => '${formatBytes(task.uploadedBytes)} / ${formatBytes(task.size)}'
          '${task.retries > 0 ? ' · 重试 ${task.retries} 次' : ''}',
    };

    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Row(
            children: <Widget>[
              Icon(
                done
                    ? (task.duplicate ? Icons.content_copy : Icons.check_circle)
                    : failed
                        ? Icons.error_outline
                        : canceled
                            ? Icons.cancel_outlined
                            : Icons.insert_drive_file_outlined,
                size: 20,
                color: failed
                    ? scheme.error
                    : done
                        ? scheme.primary
                        : scheme.onSurfaceVariant,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  task.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.bodyMedium,
                ),
              ),
              const SizedBox(width: 8),
              Text(task.state.label, style: theme.textTheme.bodySmall),
              if (!task.state.isTerminal) ...<Widget>[
                IconButton(
                  icon: const Icon(Icons.close, size: 18),
                  tooltip: '取消',
                  visualDensity: VisualDensity.compact,
                  onPressed: () => queue.cancel(task.id),
                ),
              ] else if (failed || canceled)
                IconButton(
                  icon: const Icon(Icons.refresh, size: 18),
                  tooltip: '重试',
                  visualDensity: VisualDensity.compact,
                  onPressed: () => queue.retry(task.id),
                )
              else
                IconButton(
                  icon: const Icon(Icons.clear, size: 18),
                  tooltip: '从列表移除',
                  visualDensity: VisualDensity.compact,
                  onPressed: () => queue.remove(task.id),
                ),
            ],
          ),
          const SizedBox(height: 6),
          Text(
            subtitle,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: theme.textTheme.bodySmall?.copyWith(
              color: failed ? scheme.error : scheme.onSurfaceVariant,
            ),
          ),
          if (!task.state.isTerminal) ...<Widget>[
            const SizedBox(height: 6),
            ClipRRect(
              borderRadius: BorderRadius.circular(2),
              child: LinearProgressIndicator(
                value: task.progress == 0 ? null : task.progress,
                minHeight: 4,
              ),
            ),
          ],
        ],
      ),
    );
  }
}
