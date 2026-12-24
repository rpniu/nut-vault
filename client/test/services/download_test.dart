import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nutvault/core/prefs.dart';
import 'package:nutvault/models/resource.dart';
import 'package:nutvault/services/api_service.dart';
import 'package:nutvault/services/download_service.dart';

import '../support/mock_api.dart';

/// 记录调用的假平台实现。
class FakePlatform implements DownloadPlatform {
  FakePlatform({
    this.isBrowser = false,
    this.needsPicker = true,
    this.usesSystemSaver = false,
    this.picked,
    this.defaultPath = '/下载/a.txt',
    this.failWith,
    this.saveFailWith,
    this.saveResult = 'Download/a.txt',
    this.cancelSave = false,
  });

  @override
  final bool isBrowser;

  @override
  final bool needsPicker;

  @override
  final bool usesSystemSaver;

  final String? picked;
  final String defaultPath;
  final Object? failWith;
  final Object? saveFailWith;
  final String saveResult;

  /// 模拟用户在系统文件选择器中取消。
  final bool cancelSave;

  final List<String> pickedNames = <String>[];
  final List<String> defaultNames = <String>[];
  final List<({String url, String target, int bytes})> downloads =
      <({String url, String target, int bytes})>[];
  final List<({String name, String mime, int bytes})> browserSaves =
      <({String name, String mime, int bytes})>[];

  /// 临时下载：文件名。
  final List<String> tempDownloads = <String>[];

  /// 落位时是否选择了其他位置。
  final List<bool> chooseFlags = <bool>[];

  /// 落位时传入的 MIME。
  final List<String> savedMimes = <String>[];

  /// 被清理的临时文件。
  final List<String> deletedTemps = <String>[];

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

  @override
  Future<TempFile> downloadToTemp(
    Dio dio,
    String url,
    String fileName,
    ProgressCallback? onProgress, {
    CancelToken? cancelToken,
  }) async {
    if (failWith != null) throw failWith!;
    onProgress?.call(5, 5);
    tempDownloads.add(fileName);
    return const TempFile(path: '/tmp/nv-a.txt', bytes: 5);
  }

  @override
  Future<String?> saveTempFile(
    TempFile temp, {
    required String fileName,
    required String mime,
    required bool chooseLocation,
  }) async {
    chooseFlags.add(chooseLocation);
    savedMimes.add(mime);
    if (saveFailWith != null) throw saveFailWith!;
    if (cancelSave) return null;
    return saveResult;
  }

  @override
  Future<void> deleteTemp(String path) async {
    deletedTemps.add(path);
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

  test('不弹框且无系统落位时写默认路径', () async {
    final FakePlatform platform = FakePlatform(needsPicker: false, defaultPath: '/storage/Download/a.txt');
    final DownloadService service = DownloadService(api, platform: platform);

    final DownloadResult result = await service.save(fileResource());

    expect(platform.pickedNames, isEmpty);
    expect(platform.defaultNames, <String>['a.txt']);
    expect(result.path, '/storage/Download/a.txt');
  });

  test('移动端默认写入下载目录并清理临时文件', () async {
    final FakePlatform platform = FakePlatform(
      needsPicker: false,
      usesSystemSaver: true,
      saveResult: 'Download/a.txt',
    );
    final DownloadService service = DownloadService(api, platform: platform);

    final DownloadResult result = await service.save(fileResource());

    expect(service.offersLocationChoice, isTrue);
    expect(platform.tempDownloads, <String>['a.txt']);
    expect(platform.chooseFlags, <bool>[false]);
    expect(platform.savedMimes, <String>['text/plain']);
    expect(result.path, 'Download/a.txt');
    expect(result.bytes, 5);
    // 临时文件用完即删，不留残影。
    expect(platform.deletedTemps, <String>['/tmp/nv-a.txt']);
  });

  test('移动端可选择其他位置', () async {
    final FakePlatform platform = FakePlatform(
      needsPicker: false,
      usesSystemSaver: true,
      saveResult: '所选位置',
    );
    final DownloadService service = DownloadService(api, platform: platform);

    final DownloadResult result = await service.save(
      fileResource(name: 'pic.png'),
      target: DownloadTarget.chooseLocation,
    );

    expect(platform.chooseFlags, <bool>[true]);
    expect(platform.savedMimes, <String>['image/png']);
    expect(result.path, '所选位置');
    expect(platform.deletedTemps, <String>['/tmp/nv-a.txt']);
  });

  test('移动端在系统选择器中取消时清理临时文件', () async {
    final FakePlatform platform = FakePlatform(
      needsPicker: false,
      usesSystemSaver: true,
      cancelSave: true,
    );
    final DownloadService service = DownloadService(api, platform: platform);

    await expectLater(
      service.save(fileResource(), target: DownloadTarget.chooseLocation),
      throwsA(isA<DownloadCanceledException>()),
    );
    expect(platform.deletedTemps, <String>['/tmp/nv-a.txt']);
  });

  test('系统落位失败转成接口错误', () async {
    final FakePlatform platform = FakePlatform(
      needsPicker: false,
      usesSystemSaver: true,
      saveFailWith: PlatformException(code: 'save_failed', message: '无法写入下载目录'),
    );
    final DownloadService service = DownloadService(api, platform: platform);

    await expectLater(
      service.save(fileResource()),
      throwsA(predicate((Object e) => e is ApiException && e.message == '无法写入下载目录')),
    );
    // 失败也要清理临时文件。
    expect(platform.deletedTemps, <String>['/tmp/nv-a.txt']);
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
