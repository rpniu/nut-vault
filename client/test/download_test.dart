import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nutvault/core/prefs.dart';
import 'package:nutvault/models/resource.dart';
import 'package:nutvault/services/api_service.dart';
import 'package:nutvault/services/download_service.dart';

import 'support/mock_api.dart';

/// 记录调用的假平台实现。
class FakePlatform implements DownloadPlatform {
  FakePlatform({
    this.isBrowser = false,
    this.needsPicker = true,
    this.picked,
    this.defaultPath = '/下载/a.txt',
    this.failWith,
  });

  @override
  final bool isBrowser;

  @override
  final bool needsPicker;

  final String? picked;
  final String defaultPath;
  final Object? failWith;

  final List<String> pickedNames = <String>[];
  final List<String> defaultNames = <String>[];
  final List<({String url, String target, int bytes})> downloads =
      <({String url, String target, int bytes})>[];
  final List<({String name, String mime, int bytes})> browserSaves =
      <({String name, String mime, int bytes})>[];

  @override
  Future<String?> pickSavePath(String suggestedName) async {
    pickedNames.add(suggestedName);
    return picked;
  }

  @override
  Future<String> defaultSavePath(String fileName) async {
    defaultNames.add(fileName);
    return defaultPath;
  }

  @override
  Future<int> fetchToFile(
    Dio dio,
    String url,
    String targetPath,
    ProgressCallback? onProgress,
  ) async {
    if (failWith != null) throw failWith!;
    onProgress?.call(5, 5);
    downloads.add((url: url, target: targetPath, bytes: 5));
    return 5;
  }

  @override
  Future<void> saveInBrowser(String fileName, String mime, Uint8List bytes) async {
    browserSaves.add((name: fileName, mime: mime, bytes: bytes.length));
  }
}

Resource fileResource({String id = 'r1', String name = 'a.txt'}) {
  return Resource(
    id: id,
    type: 'file',
    name: name,
    path: '/$name',
    parentPath: '/',
    kind: 'text',
    size: 5,
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Prefs prefs;
  late ApiService api;

  setUp(() async {
    prefs = await buildTestPrefs();
    api = ApiService(prefs);
  });

  test('桌面端弹保存框并流式写入所选路径', () async {
    final FakePlatform platform = FakePlatform(picked: '/Users/me/a.txt');
    final DownloadService service = DownloadService(api, platform: platform);

    final DownloadResult result = await service.save(fileResource());

    expect(platform.pickedNames, <String>['a.txt']);
    expect(result.path, '/Users/me/a.txt');
    expect(result.browserDownload, isFalse);
    expect(result.bytes, 5);
    expect(platform.downloads.single.url, '/api/resources/r1/file');
    expect(platform.downloads.single.target, '/Users/me/a.txt');
  });

  test('用户在保存框取消时不写入文件', () async {
    final FakePlatform platform = FakePlatform(picked: null);
    final DownloadService service = DownloadService(api, platform: platform);

    await expectLater(
      service.save(fileResource()),
      throwsA(isA<DownloadCanceledException>()),
    );
    expect(platform.downloads, isEmpty);
  });

  test('移动端不弹框，落到默认下载目录', () async {
    final FakePlatform platform = FakePlatform(needsPicker: false, defaultPath: '/storage/Download/a.txt');
    final DownloadService service = DownloadService(api, platform: platform);

    final DownloadResult result = await service.save(fileResource());

    expect(platform.pickedNames, isEmpty);
    expect(platform.defaultNames, <String>['a.txt']);
    expect(result.path, '/storage/Download/a.txt');
  });

  test('浏览器端取字节后交给浏览器下载', () async {
    final FakePlatform platform = FakePlatform(isBrowser: true, needsPicker: false);
    api.useHttpClientAdapter(
      MockAdapter((RequestOptions options) async {
        return ResponseBody.fromBytes(<int>[1, 2, 3, 4], 200);
      }),
    );

    final DownloadService service = DownloadService(api, platform: platform);
    final DownloadResult result = await service.save(fileResource(name: 'pic.png'));

    expect(result.browserDownload, isTrue);
    expect(result.bytes, 4);
    expect(platform.browserSaves.single.name, 'pic.png');
    expect(platform.browserSaves.single.mime, 'image/png');
    expect(platform.browserSaves.single.bytes, 4);
  });

  test('写入失败时向上抛出原始错误', () async {
    final FakePlatform platform = FakePlatform(
      picked: '/tmp/a.txt',
      failWith: const FileSystemException('磁盘已满'),
    );
    final DownloadService service = DownloadService(api, platform: platform);

    await expectLater(service.save(fileResource()), throwsA(isA<FileSystemException>()));
  });

  test('按扩展名推断 MIME', () {
    expect(mimeOf('a.PNG'), 'image/png');
    expect(mimeOf('b.jpeg'), 'image/jpeg');
    expect(mimeOf('c.mp4'), 'video/mp4');
    expect(mimeOf('d.pdf'), 'application/pdf');
    expect(mimeOf('e.md'), 'text/plain');
    expect(mimeOf('f.zip'), 'application/zip');
    expect(mimeOf('g.rar'), 'application/vnd.rar');
    expect(mimeOf('h.unknown'), 'application/octet-stream');
    expect(mimeOf('无扩展名'), 'application/octet-stream');
  });
}
