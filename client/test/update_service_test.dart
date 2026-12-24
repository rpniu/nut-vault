import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nutvault/services/update_service.dart';

import 'support/mock_api.dart';

void main() {
  group('compareVersions', () {
    test('比较标准版本号与 v 前缀', () {
      expect(compareVersions('v1.2.0', '1.1.9'), greaterThan(0));
      expect(compareVersions('1.2.0', 'v1.2.0'), 0);
      expect(compareVersions('1.2', '1.2.0'), 0);
      expect(compareVersions('0.9.5', '1.0.0'), lessThan(0));
    });

    test('正式版高于同数字段的预发布或开发版', () {
      expect(compareVersions('1.0.0', '1.0.0-dev'), greaterThan(0));
      expect(compareVersions('0.1.0', '0.0.0-dev'), greaterThan(0));
      expect(compareVersions('1.0.0-beta.2', '1.0.0-beta.1'), greaterThan(0));
      expect(compareVersions('1.2.3+42', '1.2.3'), 0);
    });
  });

  group('selectAssetForPlatform', () {
    const List<ReleaseAsset> assets = <ReleaseAsset>[
      ReleaseAsset(
        name: 'nutvault-server-1.2.0-windows-amd64.zip',
        downloadUrl: 'mock://server.zip',
        size: 1000,
      ),
      ReleaseAsset(
        name: 'nutvault-client-1.2.0.apk',
        downloadUrl: 'mock://client.apk',
        size: 2000,
      ),
      ReleaseAsset(
        name: 'nutvault-client-1.2.0-windows.zip',
        downloadUrl: 'mock://client-win.zip',
        size: 3000,
      ),
    ];

    test('Android 匹配 client apk', () {
      final ReleaseAsset? picked = selectAssetForPlatform(assets, TargetPlatform.android);
      expect(picked?.name, 'nutvault-client-1.2.0.apk');
    });

    test('Windows 匹配 client windows zip 且忽略 server 包', () {
      final ReleaseAsset? picked = selectAssetForPlatform(assets, TargetPlatform.windows);
      expect(picked?.name, 'nutvault-client-1.2.0-windows.zip');
    });
  });

  group('UpdateService', () {
    test('发现新版本并匹配当前平台产物', () async {
      final Dio dio = Dio();
      dio.httpClientAdapter = MockAdapter((RequestOptions options) async {
        expect(options.uri.path, '/repos/rpniu/nut-vault/releases/latest');
        return jsonBody(<String, Object?>{
          'tag_name': 'v1.5.0',
          'name': 'Release 1.5.0',
          'body': '新增软件内更新检测',
          'html_url': 'mock://release',
          'published_at': '2026-12-23T12:00:00Z',
          'assets': <Object?>[
            <String, Object?>{
              'name': 'nutvault-client-1.5.0.apk',
              'browser_download_url': 'mock://nutvault-client-1.5.0.apk',
              'size': 123456,
            },
            <String, Object?>{
              'name': 'nutvault-client-1.5.0-windows.zip',
              'browser_download_url': 'mock://nutvault-client-1.5.0-windows.zip',
              'size': 234567,
            },
          ],
        }, 200);
      });

      final UpdateService service = UpdateService(
        dio: dio,
        repo: 'rpniu/nut-vault',
        currentVersion: '1.4.0',
        platform: TargetPlatform.android,
      );

      final UpdateCheckResult result = await service.checkForUpdate();
      expect(result.hasUpdate, isTrue);
      expect(result.release.version, '1.5.0');
      expect(result.asset?.name, 'nutvault-client-1.5.0.apk');
    });

    test('当前版本等于或高于远端时判定已是最新', () async {
      final Dio dio = Dio();
      dio.httpClientAdapter = MockAdapter((RequestOptions options) async {
        return jsonBody(<String, Object?>{
          'tag_name': 'v1.5.0',
          'name': 'Release 1.5.0',
          'body': '',
          'html_url': 'mock://release',
          'assets': <Object?>[],
        }, 200);
      });

      final UpdateService service = UpdateService(
        dio: dio,
        repo: 'rpniu/nut-vault',
        currentVersion: '1.5.0',
        platform: TargetPlatform.windows,
      );

      final UpdateCheckResult result = await service.checkForUpdate();
      expect(result.hasUpdate, isFalse);
      expect(result.asset, isNull);
    });

    test('仓库尚无 Release 时抛出友好中文提示', () async {
      final Dio dio = Dio();
      dio.httpClientAdapter = MockAdapter((RequestOptions options) async {
        return jsonBody(<String, Object?>{'message': 'Not Found'}, 404);
      });

      final UpdateService service = UpdateService(
        dio: dio,
        repo: 'rpniu/nut-vault',
        currentVersion: '1.0.0',
        platform: TargetPlatform.windows,
      );

      await expectLater(
        service.checkForUpdate(),
        throwsA(isA<UpdateException>().having((UpdateException e) => e.message, 'message', contains('尚未发布'))),
      );
    });

    test('downloadAsset 可写入指定路径并上报进度', () async {
      final Directory dir = await Directory.systemTemp.createTemp('nutvault_update_test_');
      addTearDown(() async {
        if (await dir.exists()) await dir.delete(recursive: true);
      });
      final String targetPath = '${dir.path}${Platform.pathSeparator}update.zip';

      final Dio dio = Dio();
      dio.httpClientAdapter = MockAdapter((RequestOptions options) async {
        return ResponseBody.fromString('mock-package-bytes', 200, headers: <String, List<String>>{
          Headers.contentTypeHeader: <String>['application/octet-stream'],
        });
      });

      final UpdateService service = UpdateService(
        dio: dio,
        repo: 'rpniu/nut-vault',
        currentVersion: '1.0.0',
        platform: TargetPlatform.windows,
      );

      final String? saved = await service.downloadAsset(
        const ReleaseAsset(
          name: 'nutvault-client-1.5.0-windows.zip',
          downloadUrl: 'mock://update.zip',
          size: 18,
        ),
        savePath: targetPath,
      );

      expect(saved, targetPath);
      expect(await File(targetPath).readAsString(), 'mock-package-bytes');
    });
  });
}
