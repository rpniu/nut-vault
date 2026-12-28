import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nutvault/core/prefs.dart';
import 'package:nutvault/models/resource.dart';
import 'package:nutvault/pages/preview_page.dart';
import 'package:nutvault/services/api_service.dart';
import 'package:nutvault/services/local_saved_service.dart';
import 'package:nutvault/services/preview_providers.dart';
import 'package:nutvault/services/preview_source.dart';
import 'package:nutvault/services/providers.dart';
import 'package:nutvault/widgets/preview/fallback_preview.dart';
import 'package:nutvault/widgets/preview/markdown_preview.dart';
import 'package:nutvault/widgets/preview/markdown_view.dart';
import 'package:nutvault/widgets/preview/text_preview.dart';

import '../support/mock_api.dart';

/// 把一份内容写进临时目录的「本地已保存」里，返回服务、清单项与临时目录。
Future<(LocalSavedService, SavedResource, Directory)> _saveLocal(
  String id,
  String name,
  String kind,
  String content, {
  String mime = 'text/plain',
}) async {
  final Directory dir = await Directory.systemTemp.createTemp('nutvault_local_preview_');
  final Dio dio = Dio();
  dio.httpClientAdapter = MockAdapter((RequestOptions options) async {
    return ResponseBody.fromString(content, 200);
  });
  final LocalSavedService service = LocalSavedService(baseDirOverride: dir.path);
  final Resource resource = Resource(
    id: id,
    type: 'file',
    name: name,
    path: '/$name',
    parentPath: '/',
    kind: kind,
    mime: mime,
    size: content.length,
  );
  final SavedResource saved = await service.saveFromNetwork(
    dio: dio,
    url: 'mock://$id',
    resource: resource,
    mime: mime,
  );
  return (service, saved, dir);
}

Resource _resourceOf(SavedResource saved) {
  return Resource(
    id: saved.id,
    type: 'file',
    name: saved.name,
    path: '/${saved.name}',
    parentPath: '/',
    kind: saved.kind,
    mime: saved.mime,
    size: saved.size,
  );
}

Future<void> _pumpPreview(
  WidgetTester tester,
  Prefs prefs,
  ApiService api,
  Resource initial,
  PreviewSourceFactory factory, {
  List<Resource> siblings = const <Resource>[],
}) async {
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        prefsProvider.overrideWithValue(prefs),
        apiServiceProvider.overrideWithValue(api),
      ],
      child: MaterialApp(
        home: PreviewPage(
          initial: initial,
          siblings: siblings,
          sourceFactory: factory,
        ),
      ),
    ),
  );
  // 解析来源与读取内容都是真实文件 IO：FakeAsync 下每个 IO 步骤都要等真实事件循环，
  // 所以循环「给真实时间 + 刷新」，直到后续回调逐个执行完。
  for (int round = 0; round < 24; round++) {
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 40)));
    await tester.pump(const Duration(milliseconds: 40));
    await tester.pump(const Duration(milliseconds: 40));
  }
}

void main() {
  test('本地来源工厂解析已保存文件，直接返回本地路径', () async {
    final (LocalSavedService service, SavedResource saved, Directory dir) =
        await _saveLocal('l1', 'note.txt', 'text', 'hello local');
    addTearDown(() async {
      if (await dir.exists()) await dir.delete(recursive: true);
    });

    final LocalPreviewSourceFactory factory =
        LocalPreviewSourceFactory(service, savedItems: <SavedResource>[saved]);
    expect(factory.isLocal, isTrue);
    expect(factory.loadsRemoteList, isFalse);

    final PreviewSource source = await factory.resolve(_resourceOf(saved));
    expect(source, isA<LocalPreviewSource>());
    expect(source.isLocal, isTrue);
    expect(await source.readText(), 'hello local');
    expect(source.streamingEndpoint(), isNull);

    final PreparedContentFile prepared = await source.materialize();
    expect(prepared.isTemporary, isFalse);
    expect(await File(prepared.path).readAsString(), 'hello local');
  });

  test('本地清单没有该文件或磁盘文件已丢失时给出明确错误', () async {
    final (LocalSavedService service, SavedResource saved, Directory dir) =
        await _saveLocal('l2', 'gone.txt', 'text', 'bye');
    addTearDown(() async {
      if (await dir.exists()) await dir.delete(recursive: true);
    });

    // 清单里找不到。
    const LocalPreviewSourceFactory empty = LocalPreviewSourceFactory(LocalSavedService());
    expect(
      () => empty.resolve(_resourceOf(saved)),
      throwsA(isA<PreviewException>().having(
        (PreviewException e) => e.message,
        'message',
        contains('本地文件不存在'),
      )),
    );

    // 清单里有但磁盘上已被删除。
    final LocalPreviewSourceFactory factory =
        LocalPreviewSourceFactory(service, savedItems: <SavedResource>[saved]);
    final PreviewSource source = await factory.resolve(_resourceOf(saved));
    await source.materialize();
    await dir.delete(recursive: true);
    expect(
      () => source.materialize(),
      throwsA(isA<PreviewException>().having(
        (PreviewException e) => e.message,
        'message',
        contains('不存在'),
      )),
    );
  });

  test('本地来源直接读磁盘文本，缺失文件转成可读错误', () async {
    final Directory dir = await Directory.systemTemp.createTemp('nutvault_local_src_');
    addTearDown(() => dir.delete(recursive: true));
    final File file = File('${dir.path}/a.dart');
    await file.writeAsString('void main() {}');
    const Resource resource = Resource(
      id: 'x', type: 'file', name: 'a.dart', path: '/a.dart', parentPath: '/', kind: 'text',
    );

    final LocalPreviewSource source = LocalPreviewSource(resource: resource, path: file.path);
    expect(await source.readText(maxBytes: 4), 'void');

    final LocalPreviewSource missing =
        LocalPreviewSource(resource: resource, path: '${dir.path}/nope.dart');
    expect(
      () => missing.readText(),
      throwsA(isA<PreviewException>().having(
        (PreviewException e) => e.message,
        'message',
        contains('本地文件不存在'),
      )),
    );
  });

  testWidgets('本地文本走同一预览页：行号展示、不显示云端下载按钮', (WidgetTester tester) async {
    final Prefs prefs = await buildTestPrefs();
    final ApiService api = ApiService(prefs);
    // widget 测试跑在 FakeAsync 里，真实文件 IO 必须放进 tester.runAsync，否则 await 永远不返回。
    final (LocalSavedService service, SavedResource saved, Directory dir) = (await tester.runAsync(
      () => _saveLocal('l3', 'note.txt', 'text', 'first line\nsecond line'),
    ))!;
    addTearDown(() => dir.delete(recursive: true).ignore());
    final LocalPreviewSourceFactory factory =
        LocalPreviewSourceFactory(service, savedItems: <SavedResource>[saved]);

    await _pumpPreview(tester, prefs, api, _resourceOf(saved), factory);

    expect(find.byType(TextPreview), findsOneWidget);
    expect(find.text('  1\n  2'), findsOneWidget);
    expect(find.text('first line\nsecond line'), findsOneWidget);
    expect(find.text('复制全文'), findsOneWidget);
    expect(find.byIcon(Icons.download_rounded), findsNothing);
  });

  testWidgets('本地 Markdown 文件交给 Markdown 视图', (WidgetTester tester) async {
    final Prefs prefs = await buildTestPrefs();
    final ApiService api = ApiService(prefs);
    final (LocalSavedService service, SavedResource saved, Directory dir) = (await tester.runAsync(
      () => _saveLocal('l4', 'readme.md', 'text', '# 标题\n\n正文段落'),
    ))!;
    addTearDown(() => dir.delete(recursive: true).ignore());
    final LocalPreviewSourceFactory factory =
        LocalPreviewSourceFactory(service, savedItems: <SavedResource>[saved]);

    await _pumpPreview(tester, prefs, api, _resourceOf(saved), factory);

    expect(find.byType(MarkdownPreview), findsOneWidget);
    expect(find.text('标题'), findsOneWidget);
    expect(find.text('正文段落'), findsOneWidget);
  });

  testWidgets('本地不支持的二进制给出提示与系统应用兑底', (WidgetTester tester) async {
    final Prefs prefs = await buildTestPrefs();
    final ApiService api = ApiService(prefs);
    final (LocalSavedService service, SavedResource saved, Directory dir) = (await tester.runAsync(
      () => _saveLocal('l5', 'data.bin', 'other', 'binary', mime: 'application/octet-stream'),
    ))!;
    addTearDown(() => dir.delete(recursive: true).ignore());
    final LocalPreviewSourceFactory factory =
        LocalPreviewSourceFactory(service, savedItems: <SavedResource>[saved]);

    await _pumpPreview(tester, prefs, api, _resourceOf(saved), factory);

    expect(find.byType(PreviewFallback), findsOneWidget);
    expect(find.textContaining('暂不支持应用内预览'), findsOneWidget);
    expect(find.text('用系统应用打开'), findsOneWidget);
    expect(find.text('将直接用系统应用打开本地文件'), findsOneWidget);
  });

  testWidgets('本地兑底卡片把原始本地路径直接交给系统打开', (WidgetTester tester) async {
    late final Directory dir;
    late final File file;
    await tester.runAsync(() async {
      dir = await Directory.systemTemp.createTemp('nutvault_local_open_');
      file = File('${dir.path}/data.bin');
      await file.writeAsBytes(<int>[1, 2, 3]);
    });
    addTearDown(() => dir.delete(recursive: true).ignore());
    const Resource resource = Resource(
      id: 'l6', type: 'file', name: 'data.bin', path: '/data.bin', parentPath: '/', kind: 'other',
    );
    final LocalPreviewSource source = LocalPreviewSource(resource: resource, path: file.path);
    String? openedPath;

    await tester.pumpWidget(
      ProviderScope(
        child: MaterialApp(
          home: Scaffold(
            body: PreviewFallback(
              source: source,
              resource: resource,
              reason: '该类型暂不支持应用内预览，可用系统应用打开',
              openHandler: (String path, String? mime) async {
                openedPath = path;
              },
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.text('用系统应用打开'));
    await tester.pump();
    // materialize 走真实文件 IO：给真实事件循环时间，再刷新让后续回调执行。
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 300)));
    await tester.pump();
    await tester.pump();

    expect(openedPath, file.path);
  });

  testWidgets('Markdown 视图把标题、列表与代码块排版出来', (WidgetTester tester) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: MarkdownView(source: '# 标题\n\n- 项目一\n- 项目二\n\n`code` 与 **粗体**'),
          ),
        ),
      ),
    );

    expect(find.text('标题'), findsOneWidget);
    expect(find.textContaining('项目一'), findsOneWidget);
    expect(find.textContaining('粗体'), findsOneWidget);
  });

  testWidgets('Markdown 视图紧凑模式支持更新日志常见语法并保留逐行换行', (WidgetTester tester) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: MarkdownView(
              source: '## 更新内容\n\n> 重要说明\n\n第一行说明\n第二行说明\n\n1. 支持 `dart` 高亮\n- 修复 **问题** 与 ~~旧逻辑~~\n\n---\n\n```dart\nfinal a = 1;\n```',
              fontSize: 12.5,
            ),
          ),
        ),
      ),
    );

    expect(find.text('更新内容'), findsOneWidget);
    expect(find.text('重要说明'), findsOneWidget);
    expect(find.text('第一行说明\n第二行说明'), findsOneWidget);
    expect(find.text('1.'), findsOneWidget);
    expect(find.textContaining('dart'), findsWidgets);
    expect(find.textContaining('问题'), findsOneWidget);
    expect(find.byType(Divider), findsOneWidget);
  });
}
