import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nutvault/core/prefs.dart';
import 'package:nutvault/models/resource.dart';
import 'package:nutvault/pages/browser_page.dart';
import 'package:nutvault/services/api_service.dart';
import 'package:nutvault/services/auth_providers.dart';
import 'package:nutvault/services/providers.dart';
import 'package:nutvault/widgets/resource_views.dart';

import '../support/mock_api.dart';

class _SignedInAuthNotifier extends AuthNotifier {
  _SignedInAuthNotifier(this._user);

  final User _user;

  @override
  AuthState build() => AuthState(AuthStatus.signedIn, user: _user);
}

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
  tester.view.physicalSize = const Size(412, 915);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(() {
    tester.view.resetPhysicalSize();
    tester.view.resetDevicePixelRatio();
  });

  const User user = User(id: 1, username: 'admin', role: 'admin');
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        prefsProvider.overrideWithValue(prefs),
        apiServiceProvider.overrideWithValue(api),
        authProvider.overrideWith(() => _SignedInAuthNotifier(user)),
      ],
      child: MaterialApp(
        home: BrowserPage(user: user),
      ),
    ),
  );
  await tester.pump();
  for (int i = 0; i < 6; i++) {
    await tester.pump(const Duration(milliseconds: 50));
  }
}

void main() {
  testWidgets('统一安卓布局显示文件列表，可进入子目录且顶栏无上一级图标', (WidgetTester tester) async {
    final Prefs prefs = await buildTestPrefs();
    final ApiService api = buildBrowserApi(prefs, <String>[]);

    await pumpBrowser(tester, api, prefs);

    // 列表视图显示目录与文件。
    expect(find.text('素材/'), findsOneWidget);
    expect(find.text('a.txt'), findsOneWidget);

    // 点击目录进入。
    await tester.tap(find.text('素材/'));
    await tester.pump();
    for (int i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }

    expect(find.text('inner.png'), findsOneWidget);
    // 顶栏标题更新为当前目录，且不再显示上一级箭头图标。
    expect(find.widgetWithText(AppBar, '素材'), findsOneWidget);
    expect(find.byIcon(Icons.arrow_upward_rounded), findsNothing);
  });

  testWidgets('更多菜单可切换视图到网格', (WidgetTester tester) async {
    final Prefs prefs = await buildTestPrefs();
    final ApiService api = buildBrowserApi(prefs, <String>[]);

    await pumpBrowser(tester, api, prefs);
    expect(find.byType(ListView), findsWidgets);
    expect(find.byType(GridView), findsNothing);

    await tester.tap(find.byTooltip('更多操作'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('网格视图'));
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

  testWidgets('更多菜单切换排序字段会按新参数重新请求', (WidgetTester tester) async {
    final Prefs prefs = await buildTestPrefs();
    final List<String> sorts = <String>[];
    final ApiService api = buildBrowserApi(prefs, sorts);

    await pumpBrowser(tester, api, prefs);
    expect(sorts, isNotEmpty);
    expect(sorts.last, 'name');

    await tester.tap(find.byTooltip('更多操作'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('按大小排序'));
    await tester.pump();
    for (int i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }

    expect(sorts.last, 'size');
  });

  testWidgets('浏览页无右下角上传按钮', (WidgetTester tester) async {
    final Prefs prefs = await buildTestPrefs();
    final ApiService api = buildBrowserApi(prefs, <String>[]);

    await pumpBrowser(tester, api, prefs);

    expect(find.byType(FloatingActionButton), findsNothing);
  });

  testWidgets('双层返回回到上一次目录，根目录首次返回提示退出', (WidgetTester tester) async {
    final Prefs prefs = await buildTestPrefs();
    final ApiService api = buildBrowserApi(prefs, <String>[]);

    await pumpBrowser(tester, api, prefs);
    await tester.tap(find.text('素材/'));
    await tester.pump();
    for (int i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
    expect(find.text('inner.png'), findsOneWidget);

    // 第一次返回回到上一次浏览的根目录。
    await tester.binding.handlePopRoute();
    await tester.pump();
    for (int i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
    expect(find.text('a.txt'), findsOneWidget);

    // 根目录再次返回，提示再按一次退出应用。
    await tester.binding.handlePopRoute();
    await tester.pump();
    expect(find.text('再按一次返回退出应用'), findsOneWidget);

    // 推进 showTipPopup 的自动消失定时器，避免测试结束时残留 pending timer。
    await tester.pump(const Duration(seconds: 2));
    expect(find.text('再按一次返回退出应用'), findsNothing);
  });

  testWidgets('下拉刷新重新加载当前目录与目录树', (WidgetTester tester) async {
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
    final RefreshIndicator indicator =
        tester.widget<RefreshIndicator>(find.byType(RefreshIndicator));
    final Future<void> refresh = indicator.onRefresh();
    await tester.pump();
    for (int i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
    await refresh;

    expect(find.text('b.txt'), findsOneWidget);
    expect(find.text('a.txt'), findsNothing);
    expect(find.text('已刷新'), findsOneWidget);
    // 50 来自当前目录列表刷新；打开抽屉后目录树会重新请求（limit 200）。
    expect(rootRequestLimits.where((int limit) => limit == 50), hasLength(1));

    // 推进刷新提示定时器，避免测试结束时残留 pending timer。
    await tester.pump(const Duration(seconds: 2));

    await tester.tap(find.byTooltip('目录'));
    // 目录树加载时有无限旋转的进度指示器，不能用 pumpAndSettle 等待。
    for (int i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
    expect(rootRequestLimits.where((int limit) => limit == 200), hasLength(1));
  });

  testWidgets('侧栏云端与本地收束成一行，可展开切换且设置按钮位于底部右侧', (WidgetTester tester) async {
    final Prefs prefs = await buildTestPrefs();
    final ApiService api = buildBrowserApi(prefs, <String>[]);

    await pumpBrowser(tester, api, prefs);
    await tester.tap(find.byTooltip('目录'));
    await tester.pump();
    for (int i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }

    final Finder drawer = find.byType(Drawer);
    // 默认收束为一行显示「云端」，隐藏「本地」。
    expect(find.descendant(of: drawer, matching: find.text('云端')), findsOneWidget);
    expect(find.descendant(of: drawer, matching: find.text('本地')), findsNothing);
    // 主页面 AppBar 标题仍保留「根目录」。
    expect(find.widgetWithText(AppBar, '根目录'), findsOneWidget);

    // 点击展开切换位置，显示与「云端」左对齐的「本地」。
    await tester.tap(find.descendant(of: drawer, matching: find.text('云端')));
    await tester.pump();
    expect(find.descendant(of: drawer, matching: find.text('本地')), findsOneWidget);
    expect(
      (tester.getTopLeft(find.descendant(of: drawer, matching: find.byIcon(Icons.cloud_outlined))).dx -
              tester.getTopLeft(find.descendant(of: drawer, matching: find.byIcon(Icons.lock_outline_rounded))).dx)
          .abs(),
      lessThan(2),
    );

    // 设置图标与底部登录/退出文字在同一行，且位于右侧。
    final Finder settingsBtn = find.descendant(of: drawer, matching: find.byTooltip('设置'));
    final Finder loginText = find.descendant(of: drawer, matching: find.text('退出登录'));
    final double settingsCenterY = tester.getCenter(settingsBtn).dy;
    final double loginCenterY = tester.getCenter(loginText).dy;
    expect((settingsCenterY - loginCenterY).abs(), lessThan(4));
    expect(tester.getCenter(settingsBtn).dx, greaterThan(tester.getCenter(loginText).dx));
  });

  testWidgets('长按文件夹可进入多选状态', (WidgetTester tester) async {
    final Prefs prefs = await buildTestPrefs();
    final ApiService api = buildBrowserApi(prefs, <String>[]);

    await pumpBrowser(tester, api, prefs);
    await tester.longPress(find.text('素材/'));
    await tester.pump();

    expect(find.text('已选 1 项'), findsOneWidget);
    expect(find.byTooltip('批量下载'), findsOneWidget);
  });
}
