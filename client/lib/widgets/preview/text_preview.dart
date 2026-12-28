import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/theme.dart';
import '../../services/preview_source.dart';
import '../tip_popup.dart';
import 'code_highlight.dart';
import 'preview_states.dart';

/// 文本/代码预览：独立行号列、横向滚动、可选中复制（含「复制全文」），仅加载前 2 MB（决策 65）。
///
/// 数据统一从 [PreviewSource] 读取；代码类文件在阈值内按扩展名做轻量语法着色，
/// 大文件（> 200 KB 或 > 500 行）降级为按行虚拟化的纯文本以保证滚动流畅。
class TextPreview extends ConsumerStatefulWidget {
  const TextPreview({
    super.key,
    required this.source,
    required this.fileName,
    this.size = 0,
  });

  /// 内容来源（云端接口或本地路径）。
  final PreviewSource source;

  /// 文件名，用于判断是否代码文件并选择着色规则。
  final String fileName;

  /// 文件字节数，超过预览上限时提示只显示前 2 MB。
  final int size;

  @override
  ConsumerState<TextPreview> createState() => _TextPreviewState();
}

class _TextPreviewState extends ConsumerState<TextPreview> {
  static const int _maxBytes = 2 * 1024 * 1024;
  static const int _maxHighlightBytes = 200 * 1024;
  static const int _virtualizeLineThreshold = 500;

  late Future<String> _content;

  @override
  void initState() {
    super.initState();
    _content = _load();
  }

  @override
  void didUpdateWidget(covariant TextPreview oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.source, widget.source)) {
      _content = _load();
    }
  }

  Future<String> _load() => widget.source.readText(maxBytes: _maxBytes);

  void _retry() {
    setState(() => _content = _load());
  }

  Future<void> _copyAll(String text) async {
    await Clipboard.setData(ClipboardData(text: text));
    if (!mounted) return;
    showTipPopup(context, '已复制全文');
  }

  /// 生成独立的纯行号列字符串，与正文分离避免长按复制时带上行号与分隔符。
  String _buildGutter(int lineCount) {
    final int width = lineCount.toString().length.clamp(3, 6);
    final StringBuffer buffer = StringBuffer();
    for (int i = 0; i < lineCount; i++) {
      buffer.write((i + 1).toString().padLeft(width));
      if (i < lineCount - 1) buffer.write('\n');
    }
    return buffer.toString();
  }

  @override
  Widget build(BuildContext context) {
    final ColorScheme scheme = Theme.of(context).colorScheme;
    final VaultColors vault = context.vaultColors;
    final bool truncated = widget.size > _maxBytes;
    final RegExp? syntax = syntaxPatternFor(fileName: widget.fileName);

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
        final String text = snapshot.data ?? '';
        final List<String> lines = text.split('\n');
        final bool largeText = text.length > _maxHighlightBytes || lines.length > _virtualizeLineThreshold;
        final bool highlight = syntax != null && !largeText;

        final TextStyle codeStyle = TextStyle(
          fontFamily: 'monospace',
          fontSize: 13,
          height: 1.6,
          color: scheme.onSurface,
        );
        final TextStyle gutterStyle = TextStyle(
          fontFamily: 'monospace',
          fontSize: 13,
          height: 1.6,
          color: scheme.onSurfaceVariant.withValues(alpha: 0.7),
        );
        final int gutterWidthChars = lines.length.toString().length.clamp(3, 6);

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
                  child: Column(
                    children: <Widget>[
                      Container(
                        padding: const EdgeInsets.fromLTRB(14, 6, 8, 6),
                        decoration: BoxDecoration(
                          color: scheme.surfaceContainerLow,
                          border: Border(
                            bottom: BorderSide(color: scheme.outlineVariant, width: 0.8),
                          ),
                        ),
                        child: Row(
                          children: <Widget>[
                            Text(
                              largeText ? '${lines.length} 行 · 大文件已降级为纯文本' : '${lines.length} 行',
                              style: TextStyle(
                                fontSize: 12,
                                color: scheme.onSurfaceVariant,
                                fontFeatures: const <FontFeature>[FontFeature.tabularFigures()],
                              ),
                            ),
                            const Spacer(),
                            TextButton.icon(
                              onPressed: () => _copyAll(text),
                              icon: const Icon(Icons.copy_rounded, size: 15),
                              label: const Text('复制全文', style: TextStyle(fontSize: 12)),
                              style: TextButton.styleFrom(
                                visualDensity: VisualDensity.compact,
                                minimumSize: const Size(0, 34),
                                padding: const EdgeInsets.symmetric(horizontal: 10),
                              ),
                            ),
                          ],
                        ),
                      ),
                      Expanded(
                        child: largeText
                            ? ListView.builder(
                                padding: const EdgeInsets.symmetric(vertical: 12, horizontal: 14),
                                itemCount: lines.length,
                                itemBuilder: (BuildContext context, int index) {
                                  return Row(
                                    crossAxisAlignment: CrossAxisAlignment.start,
                                    children: <Widget>[
                                      ExcludeSemantics(
                                        child: Text(
                                          (index + 1).toString().padLeft(gutterWidthChars),
                                          style: gutterStyle,
                                        ),
                                      ),
                                      const SizedBox(width: 12),
                                      Expanded(
                                        child: DecoratedBox(
                                          decoration: BoxDecoration(
                                            border: Border(
                                              left: BorderSide(
                                                color: scheme.outlineVariant.withValues(alpha: 0.6),
                                                width: 0.8,
                                              ),
                                            ),
                                          ),
                                          child: Padding(
                                            padding: const EdgeInsets.only(left: 12),
                                            child: SingleChildScrollView(
                                              scrollDirection: Axis.horizontal,
                                              child: SelectableText(lines[index], style: codeStyle),
                                            ),
                                          ),
                                        ),
                                      ),
                                    ],
                                  );
                                },
                              )
                            : SingleChildScrollView(
                                padding: const EdgeInsets.all(14),
                                child: Row(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: <Widget>[
                                    ExcludeSemantics(
                                      child: Text(_buildGutter(lines.length), style: gutterStyle),
                                    ),
                                    const SizedBox(width: 12),
                                    Expanded(
                                      child: DecoratedBox(
                                        decoration: BoxDecoration(
                                          border: Border(
                                            left: BorderSide(
                                              color: scheme.outlineVariant.withValues(alpha: 0.6),
                                              width: 0.8,
                                            ),
                                          ),
                                        ),
                                        child: Padding(
                                          padding: const EdgeInsets.only(left: 12),
                                          child: SingleChildScrollView(
                                            scrollDirection: Axis.horizontal,
                                            child: highlight
                                                ? SelectableText.rich(
                                                    TextSpan(
                                                      style: codeStyle,
                                                      children: highlightCodeToSpans(
                                                        text,
                                                        palette: CodePalette.of(scheme),
                                                        fileName: widget.fileName,
                                                      ),
                                                    ),
                                                  )
                                                : SelectableText(text, style: codeStyle),
                                          ),
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                      ),
                    ],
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
