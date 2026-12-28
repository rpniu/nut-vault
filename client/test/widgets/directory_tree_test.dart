import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nutvault/core/prefs.dart';
import 'package:nutvault/core/theme.dart';
import 'package:nutvault/models/resource.dart';
import 'package:nutvault/services/browser_providers.dart';
import 'package:nutvault/services/local_saved_providers.dart';
import 'package:nutvault/services/local_saved_service.dart';
import 'package:nutvault/services/providers.dart';
import 'package:nutvault/widgets/directory_tree.dart';

import '../support/mock_api.dart';

class _EmptyLocalSavedNotifier extends LocalSavedNotifier {
  @override
  Future<List<SavedResource>> build() async => const <SavedResource>[];
}

Resource _dir(String id, String name, String path, String parentPath, {int count = 2}) {
  return Resource(
    id: id,
    type: 'dir',
    name: name,
    path: path,
    parentPath: parentPath,
    kind: 'dir',
    itemCount: count,
  );
}

ProviderContainer _makeContainer(Map<String, List<Resource>> tree, Prefs prefs) {
  return ProviderContainer(
    overrides: [
      prefsProvider.overrideWithValue(prefs),
      localSavedProvider.overrideWith(_EmptyLocalSavedNotifier.new),
      directoryChildrenProvider.overrideWith(
        (Ref ref, String path) async => tree[path] ?? const <Resource>[],
      ),
    ],
  );
}

Future<void> _pumpTree(
  WidgetTester tester,
  ProviderContainer container, {
  VoidCallback? onSelected,
}) async {
  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: MaterialApp(
        theme: buildTheme(Brightness.light),
        home: Scaffold(
          body: SizedBox(
            width: 300,
            child: DirectoryTree(onSelected: onSelected),
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
  test('ancestorPathsOf 返回不含自身的祖先路径链路', () {
    expect(ancestorPathsOf('/'), isEmpty);
    expect(ancestorPathsOf('/工作'), isEmpty);
    expect(ancestorPathsOf('/工作/项目A/设计稿'), <String>['/工作', '/工作/项目A']);
  });

  test('ExpandedDirsNotifier.clearSource 仅清理指定数据源并同步持久化', () async {
    final Prefs prefs = await buildTestPrefs();
    await prefs.setExpandedDirs(<String>{'cloud:/工作', 'local:/下载'});
    final ProviderContainer container = _makeContainer(const <String, List<Resource>>{}, prefs);
    addTearDown(container.dispose);

    expect(container.read(expandedDirsProvider), <String>{'cloud:/工作', 'local:/下载'});
    container.read(expandedDirsProvider.notifier).clearSource(BrowserSource.cloud);
    expect(container.read(expandedDirsProvider), <String>{'local:/下载'});
    expect(prefs.expandedDirs, <String>{'local:/下载'});
  });

  testWidgets('单击展开/折叠目录且不触发跳转，双击跳转到目录', (WidgetTester tester) async {
    final Prefs prefs = await buildTestPrefs();
    final ProviderContainer container = _makeContainer(<String, List<Resource>>{
      '/': <Resource>[
        _dir('d1', '工作资料', '/工作资料', '/', count: 2),
      ],
      '/工作资料': <Resource>[
        _dir('d2', '项目A', '/工作资料/项目A', '/工作资料', count: 1),
      ],
    }, prefs);
    addTearDown(container.dispose);

    int selectedCount = 0;
    await _pumpTree(tester, container, onSelected: () => selectedCount++);

    expect(find.text('工作资料'), findsOneWidget);
    expect(find.text('项目A'), findsNothing);

    // 单击展开
    await tester.tap(find.text('工作资料'));
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pumpAndSettle();
    expect(find.text('项目A'), findsOneWidget);
    expect(container.read(currentPathProvider), '/');
    expect(selectedCount, 0);

    // 再次单击折叠
    await tester.tap(find.text('工作资料'));
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pumpAndSettle();
    expect(find.text('项目A'), findsNothing);
    expect(selectedCount, 0);

    // 双击跳转
    await tester.tap(find.text('工作资料'));
    await tester.pump(const Duration(milliseconds: 80));
    await tester.tap(find.text('工作资料'));
    await tester.pumpAndSettle();
    expect(container.read(currentPathProvider), '/工作资料');
    expect(selectedCount, 1);
  });

  testWidgets('空目录保留浅色展开箭头，双击仍可跳转进入', (WidgetTester tester) async {
    final Prefs prefs = await buildTestPrefs();
    final ProviderContainer container = _makeContainer(<String, List<Resource>>{
      '/': <Resource>[
        _dir('empty', '临时归档', '/临时归档', '/', count: 0),
      ],
    }, prefs);
    addTearDown(container.dispose);

    int selectedCount = 0;
    await _pumpTree(tester, container, onSelected: () => selectedCount++);

    expect(find.text('临时归档'), findsOneWidget);
    // 位置分组行 + 根目录 `/` 行 + 空目录本身都保留 chevron，空目录箭头为浅色。
    final Finder chevrons = find.byIcon(Icons.chevron_right_rounded);
    expect(chevrons, findsNWidgets(3));
    final Icon emptyChevron = tester.widget<Icon>(chevrons.last);
    final Icon locationChevron = tester.widget<Icon>(chevrons.first);
    expect(emptyChevron.color!.a, lessThan(locationChevron.color!.a));

    await tester.tap(find.text('临时归档'));
    await tester.pump(const Duration(milliseconds: 80));
    await tester.tap(find.text('临时归档'));
    await tester.pumpAndSettle();
    expect(container.read(currentPathProvider), '/临时归档');
    expect(selectedCount, 1);
  });
}
