import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nutvault/services/update_service.dart';

import '../support/mock_api.dart';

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
        name: 'nutvault-client-1.2.0-android-universal.apk',
        downloadUrl: 'mock://client.apk',
        size: 2000,
      ),
      ReleaseAsset(
        name: 'nutvault-client-1.2.0-windows-x64.zip',
        downloadUrl: 'mock://client-win-x64.zip',
        size: 3000,
      ),
      ReleaseAsset(
        name: 'nutvault-client-1.2.0-windows.zip',
        downloadUrl: 'mock://client-win.zip',
        size: 3000,
      ),
      ReleaseAsset(
        name: 'SHA256SUMS.txt',
        downloadUrl: 'mock://SHA256SUMS.txt',
        size: 200,
      ),
    ];

    test('Android 匹配 client apk（兼容 -android-universal.apk 与旧版 .apk）', () {
      final ReleaseAsset? picked = selectAssetForPlatform(assets, TargetPlatform.android);
      expect(picked?.name, 'nutvault-client-1.2.0-android-universal.apk');

      const List<ReleaseAsset> legacyAssets = <ReleaseAsset>[
        ReleaseAsset(
          name: 'nutvault-client-1.1.0.apk',
          downloadUrl: 'mock://client-legacy.apk',
          size: 2000,
        ),
      ];
      final ReleaseAsset? legacyPicked = selectAssetForPlatform(legacyAssets, TargetPlatform.android);
      expect(legacyPicked?.name, 'nutvault-client-1.1.0.apk');
    });

    test('Windows 优先匹配 -windows-x64.zip，兼容旧版 -windows.zip 且忽略 server 包', () {
      final ReleaseAsset? picked = selectAssetForPlatform(assets, TargetPlatform.windows);
      expect(picked?.name, 'nutvault-client-1.2.0-windows-x64.zip');

      const List<ReleaseAsset> legacyAssets = <ReleaseAsset>[
        ReleaseAsset(
          name: 'nutvault-server-1.1.0-windows-amd64.zip',
          downloadUrl: 'mock://server.zip',
          size: 1000,
        ),
        ReleaseAsset(
          name: 'nutvault-client-1.1.0-windows.zip',
          downloadUrl: 'mock://client-win-legacy.zip',
          size: 3000,
        ),
      ];
      final ReleaseAsset? legacyPicked = selectAssetForPlatform(legacyAssets, TargetPlatform.windows);
      expect(legacyPicked?.name, 'nutvault-client-1.1.0-windows.zip');
    });

    test('匹配配套 SHA256SUMS.txt 校验文件', () {
      final ReleaseAsset? checksum =
          selectChecksumAsset(assets, 'nutvault-client-1.2.0-android-universal.apk');
      expect(checksum?.name, 'SHA256SUMS.txt');
    });
  });

  group('parseSha256ForAsset', () {
    test('从 SHA256SUMS.txt 解析对应文件的摘要', () {
      const String sums = '''
aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa  nutvault-client-1.2.0.apk
bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb *./nutvault-client-1.2.0-windows.zip
''';
      expect(
        parseSha256ForAsset(sums, 'nutvault-client-1.2.0.apk'),
        'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa',
      );
      expect(
        parseSha256ForAsset(sums, 'nutvault-client-1.2.0-windows.zip'),
        'bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb',
      );
      expect(parseSha256ForAsset(sums, 'missing.zip'), isNull);
    });
  });

  group('UpdateService', () {
    test('发现新版本并匹配当前平台产物与校验文件', () async {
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
            <String, Object?>{
              'name': 'SHA256SUMS.txt',
              'browser_download_url': 'mock://SHA256SUMS.txt',
              'size': 180,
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
      expect(result.checksumAsset?.name, 'SHA256SUMS.txt');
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

    test('downloadAsset 校验 SHA-256 通过后原子落位', () async {
      final Directory dir = await Directory.systemTemp.createTemp('nutvault_update_test_');
      addTearDown(() async {
        if (await dir.exists()) await dir.delete(recursive: true);
      });
      final String targetPath = '${dir.path}${Platform.pathSeparator}update.zip';
      const String payload = 'mock-package-bytes';
      final String expectedHash = sha256.convert(payload.codeUnits).toString();

      final Dio dio = Dio();
      dio.httpClientAdapter = MockAdapter((RequestOptions options) async {
        return ResponseBody.fromString(payload, 200, headers: <String, List<String>>{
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
        expectedSha256: expectedHash,
      );

      expect(saved, targetPath);
      expect(await File(targetPath).readAsString(), payload);
      expect(await File('$targetPath.part').exists(), isFalse);
    });

    test('downloadAsset 在 SHA-256 不匹配时抛错并清理 .part 残留', () async {
      final Directory dir = await Directory.systemTemp.createTemp('nutvault_update_bad_hash_');
      addTearDown(() async {
        if (await dir.exists()) await dir.delete(recursive: true);
      });
      final String targetPath = '${dir.path}${Platform.pathSeparator}update.zip';

      final Dio dio = Dio();
      dio.httpClientAdapter = MockAdapter((RequestOptions options) async {
        return ResponseBody.fromString('corrupted-data', 200, headers: <String, List<String>>{
          Headers.contentTypeHeader: <String>['application/octet-stream'],
        });
      });

      final UpdateService service = UpdateService(
        dio: dio,
        repo: 'rpniu/nut-vault',
        currentVersion: '1.0.0',
        platform: TargetPlatform.windows,
      );

      await expectLater(
        service.downloadAsset(
          const ReleaseAsset(
            name: 'nutvault-client-1.5.0-windows.zip',
            downloadUrl: 'mock://update.zip',
            size: 14,
          ),
          savePath: targetPath,
          expectedSha256: '0000000000000000000000000000000000000000000000000000000000000000',
        ),
        throwsA(isA<UpdateException>().having((UpdateException e) => e.message, 'message', contains('校验失败'))),
      );

      expect(await File(targetPath).exists(), isFalse);
      expect(await File('$targetPath.part').exists(), isFalse);
    });
  });

  group('extractChangelogSection', () {
    const String changelog = '''
# 更新日志

## v1.2.0

### 新增
- 支持轻量 Markdown 更新日志。

### 修复
- 修复重新登录状态残留问题。

## [1.1.0] - 2026-12-01

- 初始版本。
''';

    test('按版本号提取对应小节', () {
      final String notes = extractChangelogSection(changelog, '1.2.0');
      expect(notes, contains('### 新增'));
      expect(notes, contains('支持轻量 Markdown 更新日志。'));
      expect(notes, isNot(contains('初始版本')));
    });

    test('兼容带方括号与日期的标题格式', () {
      final String notes = extractChangelogSection(changelog, 'v1.1.0');
      expect(notes, '- 初始版本。');
    });

    test('未找到匹配版本时返回空字符串', () {
      expect(extractChangelogSection(changelog, '9.9.9'), isEmpty);
    });
  });

  group('CHANGELOG.md fallback', () {
    test('selectChangelogAsset 匹配 CHANGELOG.md 产物', () {
      const List<ReleaseAsset> assets = <ReleaseAsset>[
        ReleaseAsset(name: 'nutvault-client-1.5.0.apk', downloadUrl: 'mock://apk', size: 100),
        ReleaseAsset(name: 'CHANGELOG.md', downloadUrl: 'mock://changelog.md', size: 50),
      ];
      expect(selectChangelogAsset(assets)?.name, 'CHANGELOG.md');
    });

    test('Release body 为空时自动从 CHANGELOG.md 产物提取说明', () async {
      final Dio dio = Dio();
      dio.httpClientAdapter = MockAdapter((RequestOptions options) async {
        if (options.uri.path == '/repos/rpniu/nut-vault/releases/latest') {
          return jsonBody(<String, Object?>{
            'tag_name': 'v1.5.0',
            'name': 'Release 1.5.0',
            'body': '',
            'html_url': 'mock://release',
            'assets': <Object?>[
              <String, Object?>{
                'name': 'nutvault-client-1.5.0.apk',
                'browser_download_url': 'mock://nutvault-client-1.5.0.apk',
                'size': 123,
              },
              <String, Object?>{
                'name': 'CHANGELOG.md',
                'browser_download_url': 'mock://changelog.md',
                'size': 80,
              },
            ],
          }, 200);
        }
        if (options.uri.toString() == 'mock://changelog.md') {
          return ResponseBody.fromString(
            '# 更新日志\n\n## v1.5.0\n- 来自 CHANGELOG.md 的更新说明。\n',
            200,
            headers: <String, List<String>>{
              Headers.contentTypeHeader: <String>['text/plain; charset=utf-8'],
            },
          );
        }
        return jsonBody(<String, Object?>{'message': 'Not Found'}, 404);
      });

      final UpdateService service = UpdateService(
        dio: dio,
        repo: 'rpniu/nut-vault',
        currentVersion: '1.4.0',
        platform: TargetPlatform.android,
      );

      final UpdateCheckResult result = await service.checkForUpdate();
      expect(result.release.body, '- 来自 CHANGELOG.md 的更新说明。');
    });
  });
}
