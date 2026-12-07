import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';

import 'api_service.dart';

/// 托管密码的算法参数，与服务端契约一致（决策 21、67）。
class SecretParams {
  /// 对称加密算法标识。
  static const String cipher = 'aes-256-gcm';

  /// 密钥派生函数标识。
  static const String kdf = 'pbkdf2-sha256';

  /// PBKDF2 迭代次数。
  static const int iterations = 210000;

  /// 盐长度，字节。
  static const int saltBytes = 16;
}

/// 服务端保存的密文信封。
///
/// 客户端用登录密码经 PBKDF2 派生密钥，再用 AES-256-GCM 加密压缩包密码。
/// 服务端只看到盐、随机数与密文，无法解密。
class SecretEnvelope {
  const SecretEnvelope({
    required this.salt,
    required this.nonce,
    required this.ciphertext,
    this.cipher = SecretParams.cipher,
    this.kdf = SecretParams.kdf,
    this.iterations = SecretParams.iterations,
  });

  /// 盐，base64。
  final String salt;

  /// 随机数，base64。
  final String nonce;

  /// 密文与认证标签拼接后的 base64。
  final String ciphertext;

  final String cipher;
  final String kdf;
  final int iterations;

  Map<String, dynamic> toJson() => <String, dynamic>{
        'cipher': cipher,
        'kdf': kdf,
        'iterations': iterations,
        'salt': salt,
        'nonce': nonce,
        'ciphertext': ciphertext,
      };

  factory SecretEnvelope.fromJson(Map<String, dynamic> json) {
    return SecretEnvelope(
      salt: json['salt'] as String? ?? '',
      nonce: json['nonce'] as String? ?? '',
      ciphertext: json['ciphertext'] as String? ?? '',
      cipher: json['cipher'] as String? ?? SecretParams.cipher,
      kdf: json['kdf'] as String? ?? SecretParams.kdf,
      iterations: (json['iterations'] as num?)?.toInt() ?? SecretParams.iterations,
    );
  }
}

/// 密码托管：把加密文件的密码加密后备份到服务端，换设备时仍能自动填入。
class SecretService {
  SecretService(this._api);

  final ApiService _api;

  /// 加密并保存 [resourcePassword]。
  ///
  /// [loginPassword] 来自本次会话，用于派生密钥；为空时无法托管。
  Future<void> remember(
    String resourceId, {
    required String resourcePassword,
    required String loginPassword,
  }) async {
    if (resourcePassword.isEmpty) return;
    if (loginPassword.isEmpty) throw ApiException('需要重新登录才能保存密码');

    final SecretEnvelope envelope = await seal(resourcePassword, loginPassword);
    await _api.putSecret(resourceId, envelope.toJson());
  }

  /// 取回并解密托管的密码。
  ///
  /// 未托管、登录密码不正确或密文损坏时返回 null，由调用方退回手动输入。
  Future<String?> recall(String resourceId, {required String loginPassword}) async {
    if (loginPassword.isEmpty) return null;

    final Map<String, dynamic>? data = await _api.getSecret(resourceId);
    if (data == null) return null;

    try {
      return await open(SecretEnvelope.fromJson(data), loginPassword);
    } on Object {
      return null;
    }
  }

  /// 删除托管密码。
  Future<void> forget(String resourceId) => _api.deleteSecret(resourceId);

  /// 用登录密码加密明文密码，产出可直接提交的信封。
  Future<SecretEnvelope> seal(String plaintext, String loginPassword) async {
    final Uint8List salt = _randomBytes(SecretParams.saltBytes);
    final SecretKey key = await _deriveKey(loginPassword, salt);

    final AesGcm aes = AesGcm.with256bits();
    final SecretBox box = await aes.encrypt(
      utf8.encode(plaintext),
      secretKey: key,
      nonce: _randomBytes(aes.nonceLength),
    );

    // 契约里 ciphertext 一个字段承载密文与认证标签，按「密文 + 标签」拼接。
    final Uint8List payload = Uint8List.fromList(<int>[...box.cipherText, ...box.mac.bytes]);

    return SecretEnvelope(
      salt: base64Encode(salt),
      nonce: base64Encode(box.nonce),
      ciphertext: base64Encode(payload),
    );
  }

  /// 用登录密码解密信封。
  Future<String> open(SecretEnvelope envelope, String loginPassword) async {
    final Uint8List salt = base64Decode(envelope.salt);
    final SecretKey key = await _deriveKey(loginPassword, salt);

    final AesGcm aes = AesGcm.with256bits();
    final int macLength = aes.macAlgorithm.macLength;
    final Uint8List payload = base64Decode(envelope.ciphertext);
    if (payload.length < macLength) throw const FormatException('密文长度不足');

    final SecretBox box = SecretBox(
      Uint8List.sublistView(payload, 0, payload.length - macLength),
      nonce: base64Decode(envelope.nonce),
      mac: Mac(Uint8List.sublistView(payload, payload.length - macLength)),
    );

    final List<int> clear = await aes.decrypt(box, secretKey: key);
    return utf8.decode(clear);
  }

  Future<SecretKey> _deriveKey(String loginPassword, Uint8List salt) {
    final Pbkdf2 pbkdf2 = Pbkdf2(
      macAlgorithm: Hmac.sha256(),
      iterations: SecretParams.iterations,
      bits: 256,
    );
    return pbkdf2.deriveKey(
      secretKey: SecretKey(utf8.encode(loginPassword)),
      nonce: salt,
    );
  }

  static Uint8List _randomBytes(int length) {
    final Random random = Random.secure();
    return Uint8List.fromList(List<int>.generate(length, (_) => random.nextInt(256)));
  }
}
