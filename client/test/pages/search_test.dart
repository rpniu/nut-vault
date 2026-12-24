import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nutvault/core/prefs.dart';
import 'package:nutvault/pages/search_page.dart';
import 'package:nutvault/services/api_service.dart';
import 'package:nutvault/services/browser_providers.dart';
import 'package:nutvault/services/providers.dart';

import '../support/mock_api.dart';

/// 构造搜索用的 mock 客户端，记录收到的查询词。
ApiService buildSearchApi(Prefs prefs, List<String> queries) {
  final ApiService api = ApiService(prefs);
  api.useHttpClientAdapter(
    MockAdapter((options) async {
      if (options.path != '/api/resources') {
        return jsonBody(<String, Object?>{'error': 'unexpected ${options.path}'}, 404);
      }

      queries.add(options.queryParameters['q'] as String? ?? '');
      return jsonBody(<String, Object?>{
        'items': <Object>[
          <String, Object?>{
            'id': 'd1', 'type': 'dir', 'name': '素材', 'path': '/素材',
            'parent_path': '/', 'item_count': 2,
          },
          <String, Object?>{
            'id': 'f1', 'type': 'file', 'name': 'a.png', 'path': '/a.png',
            'parent_path': '/', 'kind': 'image', 'size': 100,
          },
          <String, Object?>{
            'id': 'f2', 'type': 'file', 'name': 'b.txt', 'path': '/b.txt',
            'parent_path': '/', 'kind': 'text', 'size': 10,
          },
        ],
        'next_cursor': null,
        'has_more': false,
        'total': 3,
      }, 200);
    }),
  );
  return api;
}

/// 推进若干帧，等待异步请求完成。
Future<void> pumpFrames(WidgetTester tester) async {
  for (int i = 0; i < 8; i++) {
    await tester.pump(const Duration(milliseconds: 50));
  }
}

void main() {
  testWidgets('输入停止 300ms 后才发起搜索', (WidgetTester tester) async {
    final Prefs prefs = await buildTestPrefs();
    final List<String> queries = <String>[];
    final ApiService api = buildSearchApi(prefs, queries);
    final ProviderContainer container = ProviderContainer(
      overrides: [
        prefsProvider.overrideWithValue(prefs),
        apiServiceProvider.overrideWithValue(api),
      ],
    );
    addTearDown(container.dispose);

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: const MaterialApp(home: SearchPage()),
      ),
    );
    await pumpFrames(tester);
    expect(queries, isEmpty);

    await tester.enterText(find.byType(TextField), 'logo');
    await tester.pump();
    expect(queries, isEmpty, reason: '防抖期间不应请求');

    await tester.pump(const Duration(milliseconds: 300));
    await pumpFrames(tester);
    expect(queries, <String>['logo']);
  });

  testWidgets('结果按类型分组展示', (WidgetTester tester) async {
    final Prefs prefs = await buildTestPrefs();
    final List<String> queries = <String>[];
    final ApiService api = buildSearchApi(prefs, queries);

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          prefsProvider.overrideWithValue(prefs),
          apiServiceProvider.overrideWithValue(api),
        ],
        child: const MaterialApp(home: SearchPage()),
      ),
    );
    await pumpFrames(tester);

    await tester.enterText(find.byType(TextField), '素材');
    await tester.pump(const Duration(milliseconds: 300));
    await pumpFrames(tester);

    expect(find.text('目录（1）'), findsOneWidget);
    expect(find.text('图片（1）'), findsOneWidget);
    expect(find.text('文本（1）'), findsOneWidget);
    expect(find.text('素材/'), findsWidgets);
  });

  testWidgets('点击语法提示会拼接到查询中', (WidgetTester tester) async {
    final Prefs prefs = await buildTestPrefs();
    final List<String> queries = <String>[];
    final ApiService api = buildSearchApi(prefs, queries);

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          prefsProvider.overrideWithValue(prefs),
          apiServiceProvider.overrideWithValue(api),
        ],
        child: const MaterialApp(home: SearchPage()),
      ),
    );
    await pumpFrames(tester);

    await tester.tap(find.widgetWithText(ActionChip, ':图片'));
    await pumpFrames(tester);

    expect(queries, isNotEmpty);
    expect(queries.last, ':图片');
  });

  testWidgets('点击目录结果会切换当前目录', (WidgetTester tester) async {
    final Prefs prefs = await buildTestPrefs();
    final List<String> queries = <String>[];
    final ApiService api = buildSearchApi(prefs, queries);
    final ProviderContainer container = ProviderContainer(
      overrides: [
        prefsProvider.overrideWithValue(prefs),
        apiServiceProvider.overrideWithValue(api),
      ],
    );
    addTearDown(container.dispose);

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: const MaterialApp(home: SearchPage()),
      ),
    );
    await pumpFrames(tester);

    await tester.enterText(find.byType(TextField), '素材');
    await tester.pump(const Duration(milliseconds: 300));
    await pumpFrames(tester);

    // 搜索页是根页面，点击目录会尝试 pop；这里只验证路径状态已切换。
    await tester.tap(find.text('素材/').first);
    await pumpFrames(tester);

    expect(container.read(currentPathProvider), '/素材');
  });
}
