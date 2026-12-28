import 'package:material_ui/material_ui.dart';

/// 语法着色类别。
class CodePalette {
  const CodePalette({
    required this.plain,
    required this.comment,
    required this.string,
    required this.number,
    required this.keyword,
  });

  factory CodePalette.of(ColorScheme scheme) {
    final bool dark = scheme.brightness == Brightness.dark;
    return CodePalette(
      plain: scheme.onSurface,
      comment: dark ? const Color(0xFF7A869A) : const Color(0xFF8A8F98),
      string: dark ? const Color(0xFFC3E88D) : const Color(0xFF3F8F4A),
      number: dark ? const Color(0xFFF78C6C) : const Color(0xFFB35C00),
      keyword: dark ? const Color(0xFFC792EA) : const Color(0xFF8B3FBF),
    );
  }

  final Color plain;
  final Color comment;
  final Color string;
  final Color number;
  final Color keyword;
}

const Set<String> _keywords = <String>{
  // Dart
  'abstract', 'as', 'async', 'await', 'base', 'break', 'case', 'catch', 'class', 'const',
  'continue', 'covariant', 'default', 'deferred', 'do', 'dynamic', 'else', 'enum', 'export',
  'extends', 'extension', 'external', 'factory', 'false', 'final', 'finally', 'for', 'get',
  'hide', 'if', 'implements', 'import', 'in', 'interface', 'is', 'late', 'library', 'mixin',
  'new', 'null', 'on', 'operator', 'part', 'required', 'rethrow', 'return', 'sealed', 'set',
  'show', 'static', 'super', 'switch', 'sync', 'this', 'throw', 'true', 'try', 'typedef',
  'var', 'void', 'when', 'while', 'with', 'yield',
  // JS / TS
  'let', 'function', 'typeof', 'instanceof', 'delete', 'undefined', 'from', 'of', 'type',
  'namespace', 'declare', 'readonly', 'public', 'private', 'protected', 'module', 'satisfies',
  // Python
  'def', 'lambda', 'pass', 'raise', 'except', 'global', 'nonlocal', 'not', 'and', 'or',
  'elif', 'None', 'True', 'False', 'assert', 'del', 'self', 'cls',
  // Kotlin / Java
  'package', 'fun', 'val', 'override', 'open', 'internal', 'companion', 'object', 'data',
  'suspend', 'int', 'long', 'double', 'float', 'boolean', 'char', 'byte',
  'short', 'String', 'bool', 'synchronized', 'volatile', 'transient', 'native', 'strictfp',
  // Go / Rust / C
  'fn', 'mut', 'pub', 'crate', 'impl', 'trait', 'struct', 'match', 'loop', 'move', 'ref',
  'use', 'mod', 'unsafe', 'where', 'dyn', 'auto', 'register', 'extern', 'sizeof', 'goto',
  'union', 'signed', 'unsigned', 'usize', 'Box', 'Option', 'Result', 'Vec',
  // Shell
  'echo', 'fi', 'then', 'done', 'esac',
  // SQL
  'select', 'insert', 'update', 'create', 'table', 'drop',
  'alter', 'join', 'left', 'right', 'inner', 'outer', 'group', 'order', 'by', 'limit',
  'offset', 'having', 'distinct', 'like', 'between', 'exists', 'into', 'values', 'primary',
  'key', 'foreign', 'references', 'index', 'view',
};

String _keywordPattern() {
  final List<String> words = _keywords.toList()..sort((String a, String b) => b.length.compareTo(a.length));
  return words.map(RegExp.escape).join('|');
}

final String _keywordAlternation = _keywordPattern();

const String _number = r'\b(?:0[xX][0-9a-fA-F]+|0[bB][01]+|\d+(?:\.\d+)?(?:[eE][+-]?\d+)?)\b';

final RegExp _cLike = RegExp(
  '(?<comment>/\\*[\\s\\S]*?\\*/|//[^\n]*)'
  '|(?<string>r?\'\'\'[\\s\\S]*?\'\'\'|r?"""[\\s\\S]*?"""|r?\'(?:\\\\.|[^\'\\\\\n])*\'|r?"(?:\\\\.|[^"\\\\\n])*"|`(?:\\\\.|[^`\\\\])*`)'
  '|(?<number>$_number)'
  '|(?<keyword>\\b(?:$_keywordAlternation)\\b)',
  multiLine: true,
);

final RegExp _hash = RegExp(
  '(?<comment>#[^\n]*)'
  '|(?<string>"""[\\s\\S]*?"""|\'\'\'[\\s\\S]*?\'\'\'|[fFrRbBuU]?"(?:\\\\.|[^"\\\\\n])*"|[fFrRbBuU]?\'(?:\\\\.|[^\'\\\\\n])*\')'
  '|(?<number>$_number)'
  '|(?<keyword>\\b(?:$_keywordAlternation)\\b)',
  multiLine: true,
);

final RegExp _sql = RegExp(
  '(?<comment>--[^\n]*)'
  '|(?<string>\'(?:\'\'|[^\'])*\')'
  '|(?<number>$_number)'
  '|(?<keyword>\\b(?:$_keywordAlternation)\\b)',
  multiLine: true,
  caseSensitive: false,
);

const Set<String> _hashExts = <String>{
  'py', 'sh', 'bash', 'zsh', 'yaml', 'yml', 'toml', 'rb', 'ps1', 'env', 'ini', 'conf',
  'properties', 'dockerfile', 'gitignore', 'r', 'pl',
};

const Set<String> _cLikeExts = <String>{
  'dart', 'kt', 'kts', 'java', 'swift', 'scala', 'groovy', 'js', 'mjs', 'cjs',
  'jsx', 'ts', 'tsx', 'c', 'h', 'cc', 'cpp', 'cxx', 'hpp', 'hh', 'cs', 'go', 'rs', 'php',
  'css', 'scss', 'less', 'json', 'jsonc', 'html', 'htm', 'xml', 'svg', 'vue',
};

/// 根据语言标记或文件名推断着色规则；null 表示不做语法着色。
RegExp? syntaxPatternFor({String? language, String? fileName}) {
  String ext = '';
  final String? lang = language?.trim().toLowerCase();
  if (lang != null && lang.isNotEmpty) {
    ext = lang;
  } else if (fileName != null) {
    final int dot = fileName.lastIndexOf('.');
    ext = dot >= 0 ? fileName.substring(dot + 1).toLowerCase() : fileName.toLowerCase();
  }
  if (ext.isEmpty || ext == 'txt' || ext == 'log' || ext == 'md') return null;
  if (ext == 'sql') return _sql;
  if (_hashExts.contains(ext)) return _hash;
  if (_cLikeExts.contains(ext)) return _cLike;
  return null;
}

/// 把代码切成带样式的 span；无着色规则时返回单个 plain span。
List<InlineSpan> highlightCodeToSpans(
  String code, {
  required CodePalette palette,
  String? language,
  String? fileName,
}) {
  final RegExp? pattern = syntaxPatternFor(language: language, fileName: fileName);
  if (pattern == null) return <InlineSpan>[TextSpan(text: code, style: TextStyle(color: palette.plain))];
  final List<InlineSpan> spans = <InlineSpan>[];
  int cursor = 0;
  for (final RegExpMatch match in pattern.allMatches(code)) {
    if (match.start > cursor) {
      spans.add(TextSpan(text: code.substring(cursor, match.start), style: TextStyle(color: palette.plain)));
    }
    final String? comment = match.namedGroup('comment');
    final String? string = match.namedGroup('string');
    final String? number = match.namedGroup('number');
    final String? keyword = match.namedGroup('keyword');
    final String text = match.group(0)!;
    Color color = palette.plain;
    FontStyle? fontStyle;
    if (comment != null) {
      color = palette.comment;
      fontStyle = FontStyle.italic;
    } else if (string != null) {
      color = palette.string;
    } else if (number != null) {
      color = palette.number;
    } else if (keyword != null) {
      color = palette.keyword;
    }
    spans.add(TextSpan(text: text, style: TextStyle(color: color, fontStyle: fontStyle)));
    cursor = match.end;
  }
  if (cursor < code.length) {
    spans.add(TextSpan(text: code.substring(cursor), style: TextStyle(color: palette.plain)));
  }
  return spans;
}
