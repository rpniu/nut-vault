import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/theme.dart';
import '../../services/preview_source.dart';
import 'markdown_view.dart';
import 'preview_states.dart';

/// Markdown 预览：从统一的 [PreviewSource] 读取文本后按轻量 Markdown 排版展示。
class MarkdownPreview extends ConsumerStatefulWidget {
  const MarkdownPreview({
    super.key,
    required this.source,
    this.size = 0,
  });

  /// 内容来源（云端接口或本地路径）。
  final PreviewSource source;

  /// 文件字节数，超过预览上限时提示只显示前 2 MB。
  final int size;

  @override
  ConsumerState<MarkdownPreview> createState() => _MarkdownPreviewState();
}

class _MarkdownPreviewState extends ConsumerState<MarkdownPreview> {
  static const int _maxBytes = 2 * 1024 * 1024;

  late Future<String> _content;

  @override
  void initState() {
    super.initState();
    _content = _load();
  }

  @override
  void didUpdateWidget(covariant MarkdownPreview oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.source, widget.source)) {
      _content = _load();
    }
  }

  Future<String> _load() => widget.source.readText(maxBytes: _maxBytes);

  void _retry() {
    setState(() => _content = _load());
  }

  @override
  Widget build(BuildContext context) {
    final ColorScheme scheme = Theme.of(context).colorScheme;
    final VaultColors vault = context.vaultColors;
    final bool truncated = widget.size > _maxBytes;

    return FutureBuilder<String>(
      future: _content,
      builder: (BuildContext context, AsyncSnapshot<String> snapshot) {
        if (snapshot.connectionState == ConnectionState.waiting) {
          return const PreviewLoading();
        }
        if (snapshot.hasError) {
          return PreviewStatusCard(
            message: previewErrorMessage(snapshot.error!),
            color: scheme.error,
            actionLabel: '重试',
            onAction: _retry,
          );
        }
        return Padding(
          padding: const EdgeInsets.fromLTRB(16, 10, 16, 16),
          child: Column(
            children: <Widget>[
              if (truncated) ...<Widget>[
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 9),
                  decoration: BoxDecoration(
                    color: vault.warning.withValues(alpha: 0.12),
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Row(
                    children: <Widget>[
                      Icon(Icons.info_outline_rounded, size: 16, color: vault.warning),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          '文件较大，仅显示前 2 MB 内容',
                          style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w500, color: vault.warning),
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 10),
              ],
              Expanded(
                child: Container(
                  width: double.infinity,
                  decoration: BoxDecoration(
                    color: scheme.surfaceContainerLowest,
                    borderRadius: BorderRadius.circular(16),
                    border: Border.all(color: scheme.outlineVariant, width: 0.8),
                  ),
                  clipBehavior: Clip.antiAlias,
                  child: SingleChildScrollView(
                    padding: const EdgeInsets.all(18),
                    child: MarkdownView(source: snapshot.data ?? ''),
                  ),
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}
