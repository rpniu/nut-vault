import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:nutvault/services/upload_picker.dart';
import 'package:nutvault/services/upload_service.dart';

PickedEntry entry({
  String name = 'a.bin',
  String? path = '/tmp/a.bin',
  int? reported,
  Future<int?> Function()? readLength,
  Future<Uint8List> Function()? readBytes,
}) {
  return PickedEntry(
    name: name,
    path: path,
    reportedLength: reported,
    readLength: readLength ?? () async => null,
    readBytes: readBytes ?? () async => Uint8List.fromList(<int>[1, 2, 3]),
  );
}

void main() {
  test('原生选择器报告了长度时直接采用，不读盘', () async {
    bool read = false;
    final PickedUploads result = await resolvePickedEntries(<PickedEntry>[
      entry(
        reported: 1234,
        readLength: () async {
          read = true;
          return 999;
        },
      ),
    ]);

    expect(result.files.single.size, 1234);
    expect(result.skipped, isEmpty);
    expect(read, isFalse);
  });

  test('未报告长度时回退到磁盘读取', () async {
    final PickedUploads result = await resolvePickedEntries(<PickedEntry>[
      entry(reported: null, readLength: () async => 4096),
    ]);

    expect(result.files.single.size, 4096);
    expect(result.skipped, isEmpty);
  });

  test('读长度抛异常（选中目录）时跳过并记录', () async {
    final PickedUploads result = await resolvePickedEntries(<PickedEntry>[
      entry(name: '目录', reported: null, readLength: () async => throw StateError('不支持该请求')),
      entry(name: 'b.bin', reported: 10),
    ]);

    expect(result.files.map((UploadFile file) => file.name), <String>['b.bin']);
    expect(result.skipped, <String>['目录']);
  });

  test('空文件跳过，不按 0 字节提交', () async {
    final PickedUploads result = await resolvePickedEntries(<PickedEntry>[
      entry(name: 'empty.bin', reported: 0),
    ]);

    expect(result.files, isEmpty);
    expect(result.skipped, <String>['empty.bin']);
  });

  test('没有本地路径时读入内存并用字节长度', () async {
    final PickedUploads result = await resolvePickedEntries(<PickedEntry>[
      entry(name: 'blob.bin', path: null, reported: null, readBytes: () async => Uint8List(7)),
    ]);

    expect(result.files.single.size, 7);
    expect(result.files.single.bytes, isNotNull);
    expect(result.skipped, isEmpty);
  });
}
