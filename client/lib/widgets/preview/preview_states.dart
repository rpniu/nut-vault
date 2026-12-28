import 'package:material_ui/material_ui.dart';

/// 居中的加载指示，用于各预览组件首次加载时。
class PreviewLoading extends StatelessWidget {
  const PreviewLoading({super.key, this.label});

  final String? label;

  @override
  Widget build(BuildContext context) {
    final ColorScheme scheme = Theme.of(context).colorScheme;
    final String? text = label;
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          const CircularProgressIndicator(),
          if (text != null) ...<Widget>[
            const SizedBox(height: 12),
            Text(text, style: TextStyle(fontSize: 12.5, color: scheme.onSurfaceVariant)),
          ],
        ],
      ),
    );
  }
}

/// 统一的提示/错误卡片：说明原因，可选一个主操作（重试、用系统应用打开等）。
class PreviewStatusCard extends StatelessWidget {
  const PreviewStatusCard({
    super.key,
    required this.message,
    this.icon = Icons.error_outline_rounded,
    this.color,
    this.actionLabel,
    this.actionIcon,
    this.onAction,
  });

  final String message;
  final IconData icon;
  final Color? color;
  final String? actionLabel;
  final IconData? actionIcon;
  final VoidCallback? onAction;

  @override
  Widget build(BuildContext context) {
    final ColorScheme scheme = Theme.of(context).colorScheme;
    final Color tint = color ?? scheme.onSurfaceVariant;
    final String? label = actionLabel;
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(24),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 420),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              Icon(icon, size: 44, color: tint),
              const SizedBox(height: 14),
              Text(
                message,
                textAlign: TextAlign.center,
                style: TextStyle(fontSize: 14, height: 1.5, color: scheme.onSurfaceVariant),
              ),
              if (label != null && onAction != null) ...<Widget>[
                const SizedBox(height: 18),
                FilledButton.tonalIcon(
                  onPressed: onAction,
                  icon: Icon(actionIcon ?? Icons.refresh_rounded, size: 18),
                  label: Text(label),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}
