import 'package:material_ui/material_ui.dart';

/// 把字节数格式化为易读单位。
String formatBytes(int bytes) {
  if (bytes <= 0) return '0 B';

  const List<String> units = <String>['B', 'KB', 'MB', 'GB', 'TB'];
  double size = bytes.toDouble();
  int index = 0;
  while (size >= 1024 && index < units.length - 1) {
    size /= 1024;
    index++;
  }
  final String digits = index == 0 || size >= 100 ? size.toStringAsFixed(0) : size.toStringAsFixed(1);
  return '$digits ${units[index]}';
}

/// 把时间格式化为本地字符串，缺失时返回占位符。
String formatTime(DateTime? time) {
  if (time == null) return '—';
  final DateTime local = time.toLocal();
  String two(int n) => n.toString().padLeft(2, '0');
  return '${local.year}-${two(local.month)}-${two(local.day)} ${two(local.hour)}:${two(local.minute)}';
}

/// 资源类别或目录的中文标签。
String kindLabel(String? kind, {bool isDir = false}) {
  if (isDir) return '目录';
  switch (kind) {
    case 'image':
      return '图片';
    case 'video':
      return '视频';
    case 'audio':
      return '音频';
    case 'text':
      return '文本';
    case 'pdf':
      return 'PDF';
    case 'archive':
      return '压缩包';
    case 'other':
      return '其他';
    default:
      return '文件';
  }
}

/// 按类别给出圆润实心图标，与 Apple Files / SF Symbols 视觉密度保持一致。
IconData iconForKind(String? kind, {bool isDir = false}) {
  if (isDir) return Icons.folder_rounded;
  switch (kind) {
    case 'image':
      return Icons.image_rounded;
    case 'video':
      return Icons.play_circle_rounded;
    case 'audio':
      return Icons.audiotrack_rounded;
    case 'text':
      return Icons.description_rounded;
    case 'pdf':
      return Icons.picture_as_pdf_rounded;
    case 'archive':
      return Icons.folder_zip_rounded;
    default:
      return Icons.insert_drive_file_rounded;
  }
}

/// 把路径拆成面包屑，首项始终是根目录（决策 52）。
List<({String label, String path})> breadcrumbsOf(String path) {
  if (path.isEmpty || path == '/') {
    return <({String label, String path})>[(label: '根目录', path: '/')];
  }

  final List<({String label, String path})> crumbs = <({String label, String path})>[
    (label: '根目录', path: '/'),
  ];
  String current = '';
  for (final String segment in path.split('/').where((String s) => s.isNotEmpty)) {
    current += '/$segment';
    crumbs.add((label: segment, path: current));
  }
  return crumbs;
}

/// 当前目录的展示名，根目录用「根目录」。
String pathLabel(String path) {
  if (path.isEmpty || path == '/') return '根目录';
  final int index = path.lastIndexOf('/');
  return index < 0 ? path : path.substring(index + 1);
}
