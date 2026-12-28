import 'package:material_ui/material_ui.dart';

import 'code_highlight.dart';

/// 轻量 Markdown 渲染（决策 65 的文本预览增强，亦用于设置页更新日志展示）。
///
/// 不引入第三方 Markdown 依赖，只做常见语法的排版：标题、段落、列表、引用、
/// 分隔线、围栏代码块（带语法着色）与行内代码/粗体/斜体/删除线/链接。
class MarkdownView extends StatelessWidget {
  const MarkdownView({
    super.key,
    required this.source,
    this.fontSize = 14.5,
  });

  final String source;

  /// 正文字号；`<= 13` 时自动切换为适合弹窗/卡片的紧凑排版（如更新日志）。
  final double fontSize;

  static final RegExp _fence = RegExp(r'^```\s*([\w#+.-]*)\s*$');
  static final RegExp _heading = RegExp(r'^(#{1,6})\s+(.*)$');
  static final RegExp _hr = RegExp(r'^\s{0,3}([-*_])(?:\s*\1){2,}\s*$');
  static final RegExp _list = RegExp(r'^(\s*)([-*+]|\d+[.)])\s+(.*)$');
  static final RegExp _inlinePattern = RegExp(
    r'`([^`]+)`|\*\*(.+?)\*\*|\*([^*\n]+)\*|~~(.+?)~~|\[([^\]]+)\]\(([^)]+)\)',
  );

  bool get _compact => fontSize <= 13;

  @override
  Widget build(BuildContext context) {
    final ColorScheme scheme = Theme.of(context).colorScheme;
    final TextStyle base = TextStyle(
      fontSize: fontSize,
      height: _compact ? 1.48 : 1.65,
      color: _compact ? scheme.onSurfaceVariant : scheme.onSurface,
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: _blocks(context, scheme, base),
    );
  }

  List<Widget> _blocks(BuildContext context, ColorScheme scheme, TextStyle base) {
    final List<Widget> out = <Widget>[];
    final List<String> lines = source.replaceAll('\r\n', '\n').split('\n');
    int i = 0;
    while (i < lines.length) {
      final String trimmed = lines[i].trim();
      if (trimmed.isEmpty) {
        i++;
        continue;
      }

      // 围栏代码块
      final RegExpMatch? fence = _fence.firstMatch(trimmed);
      if (fence != null) {
        final String lang = fence.group(1) ?? '';
        final StringBuffer code = StringBuffer();
        i++;
        while (i < lines.length && !lines[i].trim().startsWith('```')) {
          code.writeln(lines[i]);
          i++;
        }
        if (i < lines.length) i++;
        final String codeText = code.toString().replaceFirst(RegExp(r'\n$'), '');
        out.add(_codeBlock(scheme, codeText, lang));
        continue;
      }

      // 分隔线
      if (_hr.hasMatch(trimmed)) {
        out.add(Padding(
          padding: EdgeInsets.symmetric(vertical: _compact ? 6 : 10),
          child: Divider(height: _compact ? 0.8 : 1, thickness: _compact ? 0.8 : null, color: scheme.outlineVariant),
        ));
        i++;
        continue;
      }

      // 标题
      final RegExpMatch? heading = _heading.firstMatch(trimmed);
      if (heading != null) {
        final int level = heading.group(1)!.length;
        final double size = switch (level) {
          1 => fontSize + (_compact ? 3.5 : 7.5),
          2 => fontSize + (_compact ? 2.0 : 4.5),
          3 => fontSize + (_compact ? 1.0 : 2.5),
          4 => fontSize + (_compact ? 0.5 : 1.0),
          _ => fontSize,
        };
        final TextStyle headingStyle = base.copyWith(
          fontSize: size,
          fontWeight: FontWeight.w700,
          color: scheme.onSurface,
          height: 1.35,
        );
        out.add(Padding(
          padding: EdgeInsets.only(
            top: level <= 2 ? (_compact ? 8 : 12) : (_compact ? 6 : 8),
            bottom: _compact ? 2 : 4,
          ),
          child: Text.rich(
            TextSpan(
              style: headingStyle,
              children: _inline(heading.group(2)!, scheme, headingStyle),
            ),
          ),
        ));
        i++;
        continue;
      }

      // 引用块
      if (trimmed.startsWith('>')) {
        final List<String> quoted = <String>[];
        while (i < lines.length && lines[i].trim().startsWith('>')) {
          quoted.add(lines[i].trim().replaceFirst(RegExp(r'^>\s?'), ''));
          i++;
        }
        final TextStyle quoteStyle = base.copyWith(color: scheme.onSurfaceVariant);
        out.add(Container(
          margin: EdgeInsets.symmetric(vertical: _compact ? 3 : 6),
          padding: _compact
              ? const EdgeInsets.symmetric(horizontal: 10, vertical: 6)
              : const EdgeInsets.only(left: 12),
          decoration: BoxDecoration(
            color: _compact ? scheme.surfaceContainerHighest.withValues(alpha: 0.55) : null,
            border: Border(
              left: BorderSide(
                color: _compact ? scheme.primary : scheme.primary.withValues(alpha: 0.55),
                width: _compact ? 2.5 : 3,
              ),
            ),
            borderRadius: _compact ? BorderRadius.circular(4) : null,
          ),
          child: Text.rich(
            TextSpan(
              style: quoteStyle,
              children: _inline(quoted.join('\n'), scheme, quoteStyle),
            ),
          ),
        ));
        continue;
      }

      // 无序 / 有序列表
      final RegExpMatch? item = _list.firstMatch(lines[i]);
      if (item != null) {
        final int indent = item.group(1)!.length;
        final String marker = item.group(2)!;
        final String bullet = marker == '-' || marker == '*' || marker == '+' ? '•' : marker;
        out.add(Padding(
          padding: EdgeInsets.only(left: indent * 6.0, top: _compact ? 1.5 : 2, bottom: _compact ? 1.5 : 2),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              SizedBox(
                width: _compact ? 18 : 24,
                child: Text(bullet, style: base.copyWith(color: scheme.onSurfaceVariant)),
              ),
              Expanded(child: Text.rich(TextSpan(style: base, children: _inline(item.group(3)!, scheme, base)))),
            ],
          ),
        ));
        i++;
        continue;
      }

      // 普通段落：合并到下一个块级语法前的行
      final List<String> paragraph = <String>[];
      while (i < lines.length) {
        final String t = lines[i].trim();
        if (t.isEmpty || _fence.hasMatch(t) || _heading.hasMatch(t) || _hr.hasMatch(t) || t.startsWith('>') || _list.hasMatch(lines[i])) {
          break;
        }
        paragraph.add(t);
        i++;
      }
      out.add(Padding(
        padding: EdgeInsets.symmetric(vertical: _compact ? 1.5 : 3),
        child: Text.rich(
          TextSpan(
            style: base,
            children: _inline(paragraph.join(_compact ? '\n' : ' '), scheme, base),
          ),
        ),
      ));
    }
    return out;
  }

  Widget _codeBlock(ColorScheme scheme, String code, String lang) {
    final CodePalette palette = CodePalette.of(scheme);
    final TextStyle style = TextStyle(
      fontFamily: 'monospace',
      fontSize: (fontSize - 2).clamp(11.0, 14.0),
      height: 1.55,
      color: palette.plain,
    );
    return Padding(
      padding: EdgeInsets.symmetric(vertical: _compact ? 4 : 6),
      child: Container(
        width: double.infinity,
        padding: EdgeInsets.all(_compact ? 8 : 12),
        decoration: BoxDecoration(
          color: scheme.surfaceContainerLow,
          borderRadius: BorderRadius.circular(_compact ? 8 : 10),
          border: Border.all(color: scheme.outlineVariant, width: 0.8),
        ),
        child: SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: Text.rich(
            TextSpan(
              style: style,
              children: highlightCodeToSpans(
                code,
                palette: palette,
                language: lang.isEmpty ? null : lang,
              ),
            ),
          ),
        ),
      ),
    );
  }

  List<InlineSpan> _inline(String text, ColorScheme scheme, TextStyle base) {
    final List<InlineSpan> spans = <InlineSpan>[];
    int cursor = 0;
    for (final RegExpMatch match in _inlinePattern.allMatches(text)) {
      if (match.start > cursor) {
        spans.add(TextSpan(text: text.substring(cursor, match.start)));
      }
      final String? code = match.group(1);
      final String? bold = match.group(2);
      final String? italic = match.group(3);
      final String? strike = match.group(4);
      final String? label = match.group(5);
      final String? url = match.group(6);
      if (code != null) {
        spans.add(TextSpan(
          text: code,
          style: TextStyle(
            fontFamily: 'monospace',
            fontSize: (base.fontSize ?? fontSize) - (_compact ? 0.5 : 1),
            color: _compact ? scheme.primary : scheme.onSurface,
            backgroundColor: _compact
                ? scheme.primary.withValues(alpha: 0.1)
                : scheme.surfaceContainerHighest.withValues(alpha: 0.7),
          ),
        ));
      } else if (bold != null) {
        spans.add(TextSpan(
          text: bold,
          style: TextStyle(fontWeight: FontWeight.w700, color: _compact ? scheme.onSurface : null),
        ));
      } else if (italic != null) {
        spans.add(TextSpan(text: italic, style: const TextStyle(fontStyle: FontStyle.italic)));
      } else if (strike != null) {
        spans.add(TextSpan(text: strike, style: const TextStyle(decoration: TextDecoration.lineThrough)));
      } else if (label != null && url != null) {
        spans.add(TextSpan(
          text: label,
          style: TextStyle(color: scheme.primary, decoration: TextDecoration.underline),
        ));
        if (label != url) {
          spans.add(TextSpan(
            text: ' ($url)',
            style: TextStyle(color: scheme.onSurfaceVariant, fontSize: (base.fontSize ?? fontSize) - 1.5),
          ));
        }
      }
      cursor = match.end;
    }
    if (cursor < text.length) {
      spans.add(TextSpan(text: text.substring(cursor)));
    }
    return spans;
  }
}
