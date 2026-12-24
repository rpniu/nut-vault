import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nutvault/core/prefs.dart';
import 'package:nutvault/services/api_service.dart';
import 'package:nutvault/services/secret_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../support/mock_api.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Prefs prefs;
  late ApiService api;

  setUp(() async {
    prefs = await buildTestPrefs();
    api = ApiService(prefs);
  });

  test('加密与解密往返得到原文', () async {
    final SecretService service = SecretService(api);
    final SecretEnvelope envelope = await service.seal('压缩包密码', '登录密码');

    expect(envelope.cipher, 'aes-256-gcm');
    expect(envelope.kdf, 'pbkdf2-sha256');
    expect(envelope.iterations, 210000);
    expect(base64Decode(envelope.salt).length, 16);
    expect(base64Decode(envelope.nonce).length, 12);
    // 密文含 16 字节认证标签。
    expect(base64Decode(envelope.ciphertext).length, greaterThan(16));

    expect(await service.open(envelope, '登录密码'), '压缩包密码');
  });

  test('登录密码不同则解密失败', () async {
    final SecretService service = SecretService(api);
    final SecretEnvelope envelope = await service.seal('p', '正确的登录密码');

    await expectLater(
      service.open(envelope, '错误的登录密码'),
      throwsA(anything),
    );
  });

  test('每次加密的盐、随机数与密文都不同', () async {
    final SecretService service = SecretService(api);

    final SecretEnvelope a = await service.seal('同一个密码', 'k');
    final SecretEnvelope b = await service.seal('同一个密码', 'k');

    expect(a.salt, isNot(b.salt));
    expect(a.nonce, isNot(b.nonce));
    expect(a.ciphertext, isNot(b.ciphertext));
    // 但都能解回原文。
    expect(await service.open(a, 'k'), '同一个密码');
    expect(await service.open(b, 'k'), '同一个密码');
  });

  test('密文被篡改时解密失败', () async {
    final SecretService service = SecretService(api);
    final SecretEnvelope envelope = await service.seal('p', 'k');

    final List<int> payload = base64Decode(envelope.ciphertext);
    payload[0] ^= 0xff;
    final SecretEnvelope tampered = SecretEnvelope(
      salt: envelope.salt,
      nonce: envelope.nonce,
      ciphertext: base64Encode(payload),
    );

    await expectLater(service.open(tampered, 'k'), throwsA(anything));
  });

  test('remember 按契约字段提交密文', () async {
    Map<String, dynamic>? putBody;
    api.useHttpClientAdapter(
      MockAdapter((RequestOptions options) async {
        if (options.method == 'PUT') {
          putBody = options.data as Map<String, dynamic>;
          return ResponseBody.fromString('', 204);
        }
        return jsonBody(<String, Object>{'error': 'unexpected'}, 404);
      }),
    );

    await SecretService(api).remember('r1', resourcePassword: 'p', loginPassword: 'login');

    expect(putBody, isNotNull);
    expect(putBody!['cipher'], 'aes-256-gcm');
    expect(putBody!['kdf'], 'pbkdf2-sha256');
    expect(putBody!['iterations'], 210000);
    expect(putBody!['salt'], isA<String>());
    expect(putBody!['nonce'], isA<String>());
    expect(putBody!['ciphertext'], isA<String>());
  });

  test('未托管密码时 recall 返回 null', () async {
    api.useHttpClientAdapter(
      MockAdapter((RequestOptions options) async {
        return jsonBody(<String, Object>{'error': '该资源未托管密码'}, 404);
      }),
    );

    expect(await SecretService(api).recall('r1', loginPassword: 'login'), isNull);
  });

  test('recall 取出托管的密文并解密', () async {
    final SecretService service = SecretService(api);
    final SecretEnvelope stored = await service.seal('压缩包密码', 'login');

    api.useHttpClientAdapter(
      MockAdapter((RequestOptions options) async {
        return jsonBody(stored.toJson(), 200);
      }),
    );

    expect(await service.recall('r1', loginPassword: 'login'), '压缩包密码');
    // 登录密码不对时退回 null，由界面提示重新输入。
    expect(await service.recall('r1', loginPassword: 'other'), isNull);
  });

  test('登录密码只留在内存，不写入本地存储', () async {
    api.useHttpClientAdapter(
      MockAdapter((RequestOptions options) async {
        return jsonBody(tokenPayload(), 200);
      }),
    );

    await api.login('admin', 'secret-password');

    expect(prefs.sessionPassword, 'secret-password');

    // 本地存储的键值里不应出现登录密码。
    final SharedPreferences raw = await SharedPreferences.getInstance();
    for (final String key in raw.getKeys()) {
      expect('${raw.get(key)}', isNot(contains('secret-password')));
    }

    await prefs.clearSession();
    expect(prefs.sessionPassword, isNull);
  });
}
