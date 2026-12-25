import 'package:flutter_test/flutter_test.dart';
import 'package:nutvault/models/resource.dart';
import 'package:nutvault/services/browser_providers.dart';
import 'package:nutvault/services/local_saved_service.dart';
import 'package:nutvault/services/local_saved_tree.dart';

SavedResource makeSaved(String id, String name, String sourcePath, {int size = 10}) {
  return SavedResource(
    id: id,
    name: name,
    kind: 'text',
    size: size,
    mime: 'text/plain',
    savedAt: DateTime(2026, 1, 1, 10, 0),
    localFileName: '${id}_$name',
    sourcePath: sourcePath,
  );
}

void main() {
  test('从 sourcePath 构建本地虚拟目录树与直接子项', () {
    final List<SavedResource> items = <SavedResource>[
      makeSaved('1', 'root.txt', '/root.txt'),
      makeSaved('2', 'a.txt', '/素材/a.txt'),
      makeSaved('3', 'b.txt', '/素材/2026/b.txt'),
      makeSaved('4', 'legacy.txt', ''),
    ];

    final List<Resource> rootDirs = buildLocalChildDirs(items, '/');
    expect(rootDirs.map((Resource e) => e.name).toList(), <String>['素材']);
    expect(rootDirs.first.itemCount, 2);

    final List<Resource> rootItems =
        listLocalDirectoryItems(items, '/', const SortOption('name', 'asc'));
    // 目录排在文件之前，无 sourcePath 的旧数据归入根目录。
    expect(rootItems.map((Resource e) => e.name).toList(), <String>['素材', 'legacy.txt', 'root.txt']);

    final List<Resource> subItems =
        listLocalDirectoryItems(items, '/素材', const SortOption('name', 'asc'));
    expect(subItems.map((Resource e) => e.name).toList(), <String>['2026', 'a.txt']);
  });

  test('expandLocalSelection 递归展开文件夹并保留相对路径', () {
    final List<SavedResource> items = <SavedResource>[
      makeSaved('1', 'root.txt', '/root.txt'),
      makeSaved('2', 'a.txt', '/素材/a.txt'),
      makeSaved('3', 'b.txt', '/素材/2026/b.txt'),
    ];
    final List<Resource> rootItems =
        listLocalDirectoryItems(items, '/', const SortOption('name', 'asc'));
    final Resource dir = rootItems.firstWhere((Resource e) => e.isDir);
    final Resource file = rootItems.firstWhere((Resource e) => e.name == 'root.txt');

    final expanded = expandLocalSelection(items, <Resource>[dir, file]);
    expect(expanded.files.map((SavedResource e) => e.id).toSet(), <String>{'1', '2', '3'});
    expect(expanded.relativeDirs['1'], '');
    expect(expanded.relativeDirs['2'], '素材');
    expect(expanded.relativeDirs['3'], '素材/2026');
  });
}
