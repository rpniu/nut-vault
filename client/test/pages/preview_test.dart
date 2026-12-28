import 'package:dio/dio.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nutvault/core/prefs.dart';
import 'package:nutvault/models/resource.dart';
import 'package:nutvault/pages/preview_page.dart';
import 'package:nutvault/services/api_service.dart';
import 'package:nutvault/services/providers.dart';
import 'package:nutvault/widgets/preview/video_preview.dart';

import '../support/mock_api.dart';

/// 构造预览用 mock：文本走 Range 请求返回内容，其余请求返回空列表。
ApiService buildPreviewApi(Prefs prefs, String textContent, List<String> ranges) {
  final ApiService api = ApiService(prefs);
  api.useHttpClientAdapter(
    MockAdapter((options) async {
      if (options.path == '/api/resources') {
        return jsonBody(<String, Object?>{
          'items': <Object>[],
          'next_cursor': null,
          'has_more': false,
          'total': 0,
        }, 200);
      }
      if (options.path.endsWith('/file')) {
        ranges.add(options.headers['Range'] as String? ?? '');
        return ResponseBody.fromString(
          textContent,
          206,
          headers: <String, List<String>>{
            Headers.contentTypeHeader: <String>['text/plain; charset=utf-8'],
          },
        );
      }
      return jsonBody(<String, Object?>{'error': 'unexpected ${options.path}'}, 404);
    }),
  );
  return api;
}

Resource makeText(String id, String name, {int size = 20}) {
  return Resource(
    id: id,
    type: 'file',
    name: name,
    path: '/$name',
    parentPath: '/',
    kind: 'text',
    size: size,
  );
}

Future<void> pumpPreview(
  WidgetTester tester,
  ApiService api,
  Prefs prefs,
  Resource initial, {
  List<Resource> siblings = const <Resource>[],
}) async {
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        prefsProvider.overrideWithValue(prefs),
        apiServiceProvider.overrideWithValue(api),
      ],
      child: MaterialApp(home: PreviewPage(initial: initial, siblings: siblings)),
    ),
  );
  for (int i = 0; i < 8; i++) {
    await tester.pump(const Duration(milliseconds: 50));
  }
}

void main() {
  testWidgets('文本预览按行号展示并支持选择', (WidgetTester tester) async {
    final Prefs prefs = await buildTestPrefs();
    final List<String> ranges = <String>[];
    final ApiService api = buildPreviewApi(prefs, 'first line\nsecond line', ranges);

    await pumpPreview(tester, api, prefs, makeText('f1', 'notes.txt'));

    expect(find.text('  1\n  2'), findsOneWidget);
    expect(find.text('first line\nsecond line'), findsOneWidget);
    expect(find.text('复制全文'), findsOneWidget);
    expect(find.byType(SelectableText), findsOneWidget);

    // 只请求前 2 MB。
    expect(ranges, isNotEmpty);
    expect(ranges.first, 'bytes=0-${2 * 1024 * 1024 - 1}');
  });

  testWidgets('大文件提示仅显示前 2 MB', (WidgetTester tester) async {
    final Prefs prefs = await buildTestPrefs();
    final ApiService api = buildPreviewApi(prefs, 'content', <String>[]);

    await pumpPreview(
      tester,
      api,
      prefs,
      makeText('f1', 'big.txt', size: 5 * 1024 * 1024),
    );

    expect(find.text('文件较大，仅显示前 2 MB 内容'), findsOneWidget);
  });

  testWidgets('图片预览显示标题与页码并可切换', (WidgetTester tester) async {
    final Prefs prefs = await buildTestPrefs();
    final ApiService api = buildPreviewApi(prefs, '', <String>[]);

    final Resource first = Resource(
      id: 'i1', type: 'file', name: 'a.png', path: '/a.png', parentPath: '/', kind: 'image', size: 100,
    );
    final Resource second = Resource(
      id: 'i2', type: 'file', name: 'b.png', path: '/b.png', parentPath: '/', kind: 'image', size: 100,
    );

    await pumpPreview(tester, api, prefs, first, siblings: <Resource>[first, second]);

    expect(find.text('a.png'), findsOneWidget);
    expect(find.text('1 / 2'), findsOneWidget);

    // 左右滑动切换到第二张。
    await tester.fling(find.byType(PageView), const Offset(-600, 0), 1200);
    await tester.pumpAndSettle();

    expect(find.text('b.png'), findsOneWidget);
    expect(find.text('2 / 2'), findsOneWidget);
  });

  testWidgets('视频无法初始化时给出提示', (WidgetTester tester) async {
    final Prefs prefs = await buildTestPrefs();
    final ApiService api = buildPreviewApi(prefs, '', <String>[]);

    final Resource video = Resource(
      id: 'v1', type: 'file', name: 'clip.mp4', path: '/clip.mp4', parentPath: '/', kind: 'video', size: 2048,
    );

    await pumpPreview(tester, api, prefs, video);
    // 测试环境没有平台播放器，初始化会挂起或失败；此处只验证组件正常渲染不崩溃。
    expect(find.byType(VideoPreview), findsOneWidget);
  });

  testWidgets('压缩包列出条目并可预览内部文本', (WidgetTester tester) async {
    final Prefs prefs = await buildTestPrefs();
    final ApiService api = ApiService(prefs);
    api.useHttpClientAdapter(
      MockAdapter((options) async {
        if (options.path == '/api/resources') {
          return jsonBody(<String, Object?>{
            'items': <Object>[], 'next_cursor': null, 'has_more': false, 'total': 0,
          }, 200);
        }
        if (options.path.endsWith('/archive')) {
          return jsonBody(<String, Object?>{
            'format': 'zip',
            'encrypted': false,
            'entries': <Object>[
              <String, Object?>{'name': 'docs/readme.md', 'size': 12, 'is_dir': false},
              <String, Object?>{'name': 'a.png', 'size': 100, 'is_dir': false},
            ],
            'total_entries': 2,
            'uncompressed_size': 112,
          }, 200);
        }
        if (options.path.endsWith('/archive/entry')) {
          return ResponseBody.fromString(
            'hello archive',
            200,
            headers: <String, List<String>>{
              Headers.contentTypeHeader: <String>['text/plain; charset=utf-8'],
            },
          );
        }
        return jsonBody(<String, Object?>{'error': 'unexpected ${options.path}'}, 404);
      }),
    );

    final Resource archive = Resource(
      id: 'z1', type: 'file', name: 'pack.zip', path: '/pack.zip', parentPath: '/', kind: 'archive', size: 1024,
    );

    await pumpPreview(tester, api, prefs, archive);

    expect(find.text('docs/readme.md'), findsWidgets);
    expect(find.textContaining('ZIP · 2 项'), findsOneWidget);

    // 点击文本条目就地预览。
    await tester.tap(find.text('docs/readme.md').first);
    await tester.pump();
    for (int i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }

    expect(find.text('hello archive'), findsOneWidget);
  });

  testWidgets('加密压缩包先要求输入密码', (WidgetTester tester) async {
    final Prefs prefs = await buildTestPrefs();
    final ApiService api = ApiService(prefs);
    api.useHttpClientAdapter(
      MockAdapter((options) async {
        if (options.path == '/api/resources') {
          return jsonBody(<String, Object?>{
            'items': <Object>[], 'next_cursor': null, 'has_more': false, 'total': 0,
          }, 200);
        }
        // 未提供密码时返回契约规定的 400。
        return jsonBody(<String, Object?>{'error': '需要密码'}, 400);
      }),
    );

    final Resource archive = Resource(
      id: 'z2', type: 'file', name: 'secret.zip', path: '/secret.zip', parentPath: '/',
      kind: 'archive', size: 1024, encrypted: true,
    );

    await pumpPreview(tester, api, prefs, archive);

    expect(find.text('需要密码'), findsOneWidget);
    expect(find.widgetWithText(TextField, '密码'), findsOneWidget);
    expect(find.widgetWithText(FilledButton, '打开'), findsOneWidget);
  });
}
