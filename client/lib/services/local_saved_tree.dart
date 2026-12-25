import '../models/resource.dart';
import 'browser_providers.dart';
import 'local_saved_service.dart';

/// 本地虚拟目录节点的 id 前缀，避免与真实文件 id 或云端目录 id 冲突。
const String kLocalDirIdPrefix = 'local-dir:';

/// 从 [SavedResource.sourcePath] 解析规范化的绝对路径；为空时退回到根目录下的文件名。
String normalizeLocalPath(SavedResource item) {
  final String raw = item.sourcePath.trim().replaceAll('\\', '/');
  if (raw.isEmpty) return '/${item.name}';
  final List<String> segments = raw.split('/').where((String s) => s.isNotEmpty).toList();
  if (segments.isEmpty) return '/${item.name}';
  return '/${segments.join('/')}';
}

/// 解析 [SavedResource] 所在的虚拟父目录路径（根目录返回 `/`）。
String localParentPathOf(SavedResource item) {
  final String fullPath = normalizeLocalPath(item);
  final int index = fullPath.lastIndexOf('/');
  if (index <= 0) return '/';
  return fullPath.substring(0, index);
}

/// 判断 [dirPath] 是否是 [item] 所在路径的祖先目录。
bool _isUnderDir(String parentOfItem, String dirPath) {
  if (dirPath == '/') return true;
  return parentOfItem == dirPath || parentOfItem.startsWith('$dirPath/');
}

/// 列出 [dirPath] 下的直接子目录（含递归文件数），按名称升序排列。
List<Resource> buildLocalChildDirs(List<SavedResource> items, String dirPath) {
  final String normalizedDir = dirPath.isEmpty ? '/' : dirPath;
  final Map<String, int> counts = <String, int>{};
  final Map<String, DateTime> latestTimes = <String, DateTime>{};

  for (final SavedResource item in items) {
    final String parent = localParentPathOf(item);
    if (!_isUnderDir(parent, normalizedDir)) continue;

    final String rest = normalizedDir == '/'
        ? (parent == '/' ? '' : parent.substring(1))
        : (parent == normalizedDir ? '' : parent.substring(normalizedDir.length + 1));
    if (rest.isEmpty) continue;

    final String childName = rest.split('/').first;
    final String childPath = normalizedDir == '/' ? '/$childName' : '$normalizedDir/$childName';
    counts[childPath] = (counts[childPath] ?? 0) + 1;
    final DateTime? prev = latestTimes[childPath];
    if (prev == null || item.savedAt.isAfter(prev)) {
      latestTimes[childPath] = item.savedAt;
    }
  }

  final List<Resource> dirs = counts.entries.map((MapEntry<String, int> entry) {
    final String childPath = entry.key;
    final String name = childPath.substring(childPath.lastIndexOf('/') + 1);
    return Resource(
      id: '$kLocalDirIdPrefix$childPath',
      type: 'dir',
      name: name,
      path: childPath,
      parentPath: normalizedDir,
      itemCount: entry.value,
      updatedAt: latestTimes[childPath],
    );
  }).toList();

  dirs.sort((Resource a, Resource b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
  return dirs;
}

/// 将 [SavedResource] 转换为浏览器视图复用的 [Resource] 模型。
Resource savedResourceToResource(SavedResource item) {
  final String fullPath = normalizeLocalPath(item);
  return Resource(
    id: item.id,
    type: 'file',
    name: item.name,
    path: fullPath,
    parentPath: localParentPathOf(item),
    kind: item.kind,
    size: item.size,
    updatedAt: item.savedAt,
  );
}

/// 列出指定本地虚拟目录下的直接子目录与文件，按 [sort] 排序且目录优先。
List<Resource> listLocalDirectoryItems(
  List<SavedResource> items,
  String dirPath,
  SortOption sort,
) {
  final String normalizedDir = dirPath.isEmpty ? '/' : dirPath;
  final List<Resource> dirs = buildLocalChildDirs(items, normalizedDir);
  final List<Resource> files = items
      .where((SavedResource item) => localParentPathOf(item) == normalizedDir)
      .map(savedResourceToResource)
      .toList();

  int compare(Resource a, Resource b) {
    final int result = switch (sort.field) {
      'modified' => (a.updatedAt ?? DateTime.fromMillisecondsSinceEpoch(0))
          .compareTo(b.updatedAt ?? DateTime.fromMillisecondsSinceEpoch(0)),
      'size' => a.size.compareTo(b.size),
      _ => a.name.toLowerCase().compareTo(b.name.toLowerCase()),
    };
    return sort.ascending ? result : -result;
  }

  dirs.sort(compare);
  files.sort(compare);
  return <Resource>[...dirs, ...files];
}

/// 展开选中的本地文件与文件夹，生成去重后的文件列表与导出时的相对目录映射。
({List<SavedResource> files, Map<String, String> relativeDirs}) expandLocalSelection(
  List<SavedResource> allItems,
  List<Resource> selected,
) {
  final Map<String, SavedResource> byId = <String, SavedResource>{
    for (final SavedResource item in allItems) item.id: item,
  };
  final Map<String, SavedResource> collected = <String, SavedResource>{};
  final Map<String, String> relativeDirs = <String, String>{};

  for (final Resource target in selected) {
    if (target.isFile) {
      final SavedResource? saved = byId[target.id];
      if (saved != null && collected.putIfAbsent(saved.id, () => saved) == saved) {
        relativeDirs.putIfAbsent(saved.id, () => '');
      }
      continue;
    }

    final String dirPath = target.path;
    final String dirParent = localParentPathOf(
      SavedResource(
        id: '',
        name: target.name,
        kind: 'other',
        size: 0,
        mime: '',
        savedAt: DateTime.fromMillisecondsSinceEpoch(0),
        localFileName: '',
        sourcePath: dirPath,
      ),
    );
    for (final SavedResource saved in allItems) {
      final String parent = localParentPathOf(saved);
      if (!_isUnderDir(parent, dirPath)) continue;
      if (!collected.containsKey(saved.id)) {
        collected[saved.id] = saved;
        // 相对于选中文件夹的父目录保留层级，如选中 /素材/照片 时文件落入 照片/子目录。
        final String rel = dirParent == '/'
            ? (parent == '/' ? '' : parent.substring(1))
            : parent.substring(dirParent.length + 1);
        relativeDirs[saved.id] = rel;
      }
    }
  }

  return (files: collected.values.toList(), relativeDirs: relativeDirs);
}
