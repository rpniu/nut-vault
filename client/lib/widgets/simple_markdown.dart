import 'package:material_ui/material_ui.dart';

/// 轻量纯 Dart Markdown 渲染组件，专用于更新日志展示。
///
/// 支持标题（# / ## / ###）、无序/有序列表、引用块、分隔线以及行内粗体（**text**）
/// 和行内代码（`code`），不引入重型第三方依赖。
class SimpleMarkdown extends StatelessWidget {
  const SimpleMarkdown({
    super.key,
    required this.data,
    this.fontSize = 12.5,
  });

  final String data;
  final double fontSize;

  @override
  Widget build(BuildContext context) {
    final ColorScheme scheme = Theme.of(context).colorScheme;
    final List<String> lines = data.replaceAll('\r\n', '\n').split('\n');
    final List<Widget> blocks = <Widget>[];

    for (final String rawLine in lines) {
      final String line = rawLine.trimRight();
      final String trimmed = line.trim();

      if (trimmed.isEmpty) {
        if (blocks.isNotEmpty) {
          blocks.add(const SizedBox(height: 6));
        }
        continue;
      }

      if (trimmed == '---' || trimmed == '***' || trimmed == '___') {
        blocks.add(
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 6),
            child: Divider(height: 0.8, thickness: 0.8, color: scheme.outlineVariant),
          ),
        );
        continue;
      }

      if (trimmed.startsWith('### ')) {
        blocks.add(
          Padding(
            padding: const EdgeInsets.only(top: 6, bottom: 2),
            child: _buildRichText(
              context,
              trimmed.substring(4),
              baseStyle: TextStyle(
                fontSize: fontSize + 1,
                fontWeight: FontWeight.w700,
                color: scheme.onSurface,
                height: 1.35,
              ),
            ),
          ),
        );
        continue;
      }

      if (trimmed.startsWith('## ')) {
        blocks.add(
          Padding(
            padding: const EdgeInsets.only(top: 8, bottom: 3),
            child: _buildRichText(
              context,
              trimmed.substring(3),
              baseStyle: TextStyle(
                fontSize: fontSize + 2,
                fontWeight: FontWeight.w700,
                color: scheme.onSurface,
                height: 1.35,
              ),
            ),
          ),
        );
        continue;
      }

      if (trimmed.startsWith('# ')) {
        blocks.add(
          Padding(
            padding: const EdgeInsets.only(top: 8, bottom: 4),
            child: _buildRichText(
              context,
              trimmed.substring(2),
              baseStyle: TextStyle(
                fontSize: fontSize + 3.5,
                fontWeight: FontWeight.w700,
                color: scheme.onSurface,
                height: 1.35,
              ),
            ),
          ),
        );
        continue;
      }

      if (trimmed.startsWith('> ')) {
        blocks.add(
          Container(
            margin: const EdgeInsets.symmetric(vertical: 3),
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
            decoration: BoxDecoration(
              color: scheme.surfaceContainerHighest.withValues(alpha: 0.55),
              border: Border(
                left: BorderSide(color: scheme.primary, width: 2.5),
              ),
              borderRadius: BorderRadius.circular(4),
            ),
            child: _buildRichText(
              context,
              trimmed.substring(2),
              baseStyle: TextStyle(
                fontSize: fontSize,
                color: scheme.onSurfaceVariant,
                height: 1.45,
              ),
            ),
          ),
        );
        continue;
      }

      if (trimmed.startsWith('- ') || trimmed.startsWith('* ')) {
        blocks.add(
          Padding(
            padding: const EdgeInsets.only(left: 4, top: 1.5, bottom: 1.5),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Padding(
                  padding: const EdgeInsets.only(top: 7, right: 8),
                  child: Container(
                    width: 4.5,
                    height: 4.5,
                    decoration: BoxDecoration(
                      color: scheme.onSurfaceVariant,
                      shape: BoxShape.circle,
                    ),
                  ),
                ),
                Expanded(
                  child: _buildRichText(
                    context,
                    trimmed.substring(2),
                    baseStyle: TextStyle(
                      fontSize: fontSize,
                      color: scheme.onSurfaceVariant,
                      height: 1.45,
                    ),
                  ),
                ),
              ],
            ),
          ),
        );
        continue;
      }

      final RegExpMatch? orderedMatch = RegExp(r'^(\d+)\.\s+(.*)$').firstMatch(trimmed);
      if (orderedMatch != null) {
        blocks.add(
          Padding(
            padding: const EdgeInsets.only(left: 2, top: 1.5, bottom: 1.5),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                SizedBox(
                  width: 20,
                  child: Text(
                    '${orderedMatch.group(1)}.',
                    style: TextStyle(
                      fontSize: fontSize,
                      color: scheme.onSurfaceVariant,
                      fontWeight: FontWeight.w600,
                      height: 1.45,
                    ),
                  ),
                ),
                Expanded(
                  child: _buildRichText(
                    context,
                    orderedMatch.group(2) ?? '',
                    baseStyle: TextStyle(
                      fontSize: fontSize,
                      color: scheme.onSurfaceVariant,
                      height: 1.45,
                    ),
                  ),
                ),
              ],
            ),
          ),
        );
        continue;
      }

      blocks.add(
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 1.5),
          child: _buildRichText(
            context,
            trimmed,
            baseStyle: TextStyle(
              fontSize: fontSize,
              color: scheme.onSurfaceVariant,
              height: 1.45,
            ),
          ),
        ),
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: blocks,
    );
  }

  Widget _buildRichText(
    BuildContext context,
    String text, {
    required TextStyle baseStyle,
  }) {
    final ColorScheme scheme = Theme.of(context).colorScheme;
    final List<InlineSpan> spans = <InlineSpan>[];
    final RegExp tokenPattern = RegExp(r'(\*\*[^*]+\*\*|`[^`]+`)');
    int lastEnd = 0;

    for (final RegExpMatch match in tokenPattern.allMatches(text)) {
      if (match.start > lastEnd) {
        spans.add(TextSpan(text: text.substring(lastEnd, match.start)));
      }
      final String token = match.group(0)!;
      if (token.startsWith('**') && token.endsWith('**')) {
        spans.add(
          TextSpan(
            text: token.substring(2, token.length - 2),
            style: baseStyle.copyWith(
              fontWeight: FontWeight.w700,
              color: scheme.onSurface,
            ),
          ),
        );
      } else if (token.startsWith('`') && token.endsWith('`')) {
        spans.add(
          TextSpan(
            text: ' ${token.substring(1, token.length - 1)} ',
            style: baseStyle.copyWith(
              fontFamily: 'monospace',
              fontSize: (baseStyle.fontSize ?? fontSize) - 0.5,
              color: scheme.primary,
              backgroundColor: scheme.primary.withValues(alpha: 0.1),
            ),
          ),
        );
      }
      lastEnd = match.end;
    }

    if (lastEnd < text.length) {
      spans.add(TextSpan(text: text.substring(lastEnd)));
    }

    return Text.rich(TextSpan(style: baseStyle, children: spans));
  }
}
