import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/theme.dart';
import '../../models/resource.dart';
import '../../services/api_service.dart';
import '../../services/providers.dart';

/// 文本预览：带行号、可选中复制，仅加载前 2 MB（决策 65）。
class TextPreview extends ConsumerStatefulWidget {
  const TextPreview({super.key, required this.resource});

  final Resource resource;

  @override
  ConsumerState<TextPreview> createState() => _TextPreviewState();
}

class _TextPreviewState extends ConsumerState<TextPreview> {
  static const int _maxBytes = 2 * 1024 * 1024;

  late Future<String> _content;

  @override
  void initState() {
    super.initState();
    _content = _load();
  }

  Future<String> _load() async {
    final String text = await ref.read(apiServiceProvider).fetchText(widget.resource.id, maxBytes: _maxBytes);
    final List<String> lines = text.split('\n');
    final StringBuffer buffer = StringBuffer();
    for (int i = 0; i < lines.length; i++) {
      buffer.write('${(i + 1).toString().padLeft(4)} │ ${lines[i]}');
      if (i < lines.length - 1) buffer.write('\n');
    }
    return buffer.toString();
  }

  @override
  Widget build(BuildContext context) {
    final ColorScheme scheme = Theme.of(context).colorScheme;
    final VaultColors vault = context.vaultColors;
    final bool truncated = widget.resource.size > _maxBytes;

    return FutureBuilder<String>(
      future: _content,
      builder: (BuildContext context, AsyncSnapshot<String> snapshot) {
        if (snapshot.connectionState == ConnectionState.waiting) {
          return const Center(child: CircularProgressIndicator());
        }
        if (snapshot.hasError) {
          final Object error = snapshot.error!;
          final String message = error is ApiException ? error.message : '$error';
          return Center(
            child: Padding(
              padding: const EdgeInsets.all(24),
              child: Text(message, textAlign: TextAlign.center, style: TextStyle(color: scheme.error)),
            ),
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
                    child: SelectableText(
                      snapshot.data ?? '',
                      style: TextStyle(
                        fontFamily: 'monospace',
                        fontSize: 13,
                        height: 1.6,
                        color: scheme.onSurface,
                      ),
                    ),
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
