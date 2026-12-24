import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nutvault/core/prefs.dart';
import 'package:nutvault/models/resource.dart';
import 'package:nutvault/pages/browser_page.dart';
import 'package:nutvault/services/api_service.dart';
import 'package:nutvault/services/providers.dart';
import 'package:nutvault/widgets/resource_views.dart';

import '../support/mock_api.dart';

/// 构造按路径返回目录内容的 mock 客户端。
ApiService buildBrowserApi(
  Prefs prefs,
  List<String> requestedSorts, {
  List<int>? rootRequestLimits,
  String Function()? rootFileName,
}) {
  final ApiService api = ApiService(prefs);
  api.useHttpClientAdapter(
    MockAdapter((options) async {
      if (options.path != '/api/resources') {
        return jsonBody(<String, Object?>{'error': 'unexpected ${options.path}'}, 404);
      }

      final String path = options.queryParameters['path'] as String? ?? '/';
      requestedSorts.add(options.queryParameters['sort'] as String? ?? '');

      if (path == '/') {
        rootRequestLimits?.add(options.queryParameters['limit'] as int);
        final String fileName = rootFileName?.call() ?? 'a.txt';
        return jsonBody(<String, Object?>{
          'items': <Object>[
            <String, Object?>{
              'id': 'd1', 'type': 'dir', 'name': '素材', 'path': '/素材',
              'parent_path': '/', 'item_count': 1,
            },
            <String, Object?>{
              'id': 'f1', 'type': 'file', 'name': fileName, 'path': '/$fileName',
              'parent_path': '/', 'kind': 'text', 'size': 12,
            },
          ],
          'next_cursor': null,
          'has_more': false,
          'total': 2,
        }, 200);
      }

      return jsonBody(<String, Object?>{
        'items': <Object>[
          <String, Object?>{
            'id': 'f2', 'type': 'file', 'name': 'inner.png', 'path': '/素材/inner.png',
            'parent_path': '/素材', 'kind': 'image', 'size': 100,
          },
        ],
        'next_cursor': null,
        'has_more': false,
        'total': 1,
      }, 200);
    }),
  );
  return api;
}

Future<void> pumpBrowser(WidgetTester tester, ApiService api, Prefs prefs) async {
  tester.view.physicalSize = const Size(1600, 1000);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(() {
    tester.view.resetPhysicalSize();
    tester.view.resetDevicePixelRatio();
  });

  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        prefsProvider.overrideWithValue(prefs),
        apiServiceProvider.overrideWithValue(api),
      ],
      child: MaterialApp(
        home: BrowserPage(user: const User(id: 1, username: 'admin', role: 'admin')),
      ),
    ),
  );
  await tester.pump();
  for (int i = 0; i < 6; i++) {
    await tester.pump(const Duration(milliseconds: 50));
  }
}

void main() {
  testWidgets('宽屏显示目录树与文件列表，可进入子目录', (WidgetTester tester) async {
    final Prefs prefs = await buildTestPrefs();
    final ApiService api = buildBrowserApi(prefs, <String>[]);

    await pumpBrowser(tester, api, prefs);

    // 列表视图显示目录与文件。
    expect(find.text('素材/'), findsWidgets);
    expect(find.text('a.txt'), findsOneWidget);

    // 点击目录进入。
    await tester.tap(find.text('素材/').first);
    await tester.pump();
    for (int i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }

    expect(find.text('inner.png'), findsOneWidget);
    // 面包屑出现当前目录。
    expect(find.widgetWithText(TextButton, '素材'), findsWidgets);
  });

  testWidgets('视图切换到网格', (WidgetTester tester) async {
    final Prefs prefs = await buildTestPrefs();
    final ApiService api = buildBrowserApi(prefs, <String>[]);

    await pumpBrowser(tester, api, prefs);
    expect(find.byType(ListView), findsWidgets);
    expect(find.byType(GridView), findsNothing);

    await tester.tap(find.byIcon(Icons.grid_view));
    await tester.pump();

    expect(find.byType(GridView), findsOneWidget);
  });

  testWidgets('视频网格显示服务端缩略图与播放标识', (WidgetTester tester) async {
    final ScrollController controller = ScrollController();
    addTearDown(controller.dispose);
    const Resource video = Resource(
      id: 'video-1',
      type: 'file',
      name: 'clip.mp4',
      path: '/clip.mp4',
      parentPath: '/',
      kind: 'video',
      size: 100,
    );

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ResourceGridView(
            items: const <Resource>[video],
            controller: controller,
            thumbnailUrl: (String id) => 'https://example.test/api/resources/$id/thumb?w=256',
            imageHeaders: const <String, String>{'Authorization': 'Bearer token'},
            onOpenDir: (Resource resource) {},
          ),
        ),
      ),
    );

    final Image image = tester.widget<Image>(find.byType(Image));
    final NetworkImage provider = image.image as NetworkImage;
    expect(provider.url, 'https://example.test/api/resources/video-1/thumb?w=256');
    expect(provider.headers, <String, String>{'Authorization': 'Bearer token'});
    expect(find.byIcon(Icons.play_arrow), findsOneWidget);
  });

  testWidgets('切换排序字段会按新参数重新请求', (WidgetTester tester) async {
    final Prefs prefs = await buildTestPrefs();
    final List<String> sorts = <String>[];
    final ApiService api = buildBrowserApi(prefs, sorts);

    await pumpBrowser(tester, api, prefs);
    expect(sorts, isNotEmpty);
    expect(sorts.last, 'name');

    await tester.tap(find.byIcon(Icons.sort));
    await tester.pumpAndSettle();
    await tester.tap(find.text('大小').last);
    await tester.pump();
    for (int i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }

    expect(sorts.last, 'size');
  });

  testWidgets('面包屑可回到根目录', (WidgetTester tester) async {
    final Prefs prefs = await buildTestPrefs();
    final ApiService api = buildBrowserApi(prefs, <String>[]);

    await pumpBrowser(tester, api, prefs);
    await tester.tap(find.text('素材/').first);
    await tester.pump();
    for (int i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
    expect(find.text('inner.png'), findsOneWidget);

    await tester.tap(find.widgetWithText(TextButton, '根目录'));
    await tester.pump();
    for (int i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }

    expect(find.text('a.txt'), findsOneWidget);
  });

  testWidgets('顶栏刷新按钮重新加载当前目录与目录树', (WidgetTester tester) async {
    final Prefs prefs = await buildTestPrefs();
    final List<int> rootRequestLimits = <int>[];
    String fileName = 'a.txt';
    final ApiService api = buildBrowserApi(
      prefs,
      <String>[],
      rootRequestLimits: rootRequestLimits,
      rootFileName: () => fileName,
    );

    await pumpBrowser(tester, api, prefs);
    expect(find.text('a.txt'), findsOneWidget);

    fileName = 'b.txt';
    rootRequestLimits.clear();
    await tester.tap(find.byTooltip('刷新'));
    await tester.pump();
    for (int i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }

    expect(find.text('b.txt'), findsOneWidget);
    expect(find.text('a.txt'), findsNothing);
    // 50 来自当前目录列表，200 来自目录树；两者都应恰好重新请求一次。
    expect(rootRequestLimits.where((int limit) => limit == 50), hasLength(1));
    expect(rootRequestLimits.where((int limit) => limit == 200), hasLength(1));
  });
}
