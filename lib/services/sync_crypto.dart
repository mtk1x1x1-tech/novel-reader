import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';

/// 同步檔加密：AES-256-GCM，金鑰由密碼以 PBKDF2-SHA256 衍生。
///
/// 檔案結構：`NSYNC1` + salt(16) + nonce(12) + mac(16) + ciphertext
/// 這樣即使檔案放在 Google Drive / iCloud / WebDAV，服務商也看不到內容。
class SyncCrypto {
  static const _magic = 'NSYNC1';
  static const _saltLen = 16;
  static const _nonceLen = 12;
  static const _macLen = 16;
  static const _iterations = 150000;

  static Future<Uint8List> encryptBytes(List<int> plain, String password) async {
    if (password.isEmpty) {
      throw const FormatException('請先設定同步密碼');
    }
    final salt = _random(_saltLen);
    final nonce = _random(_nonceLen);
    final key = await _derive(password, salt);
    final box = await AesGcm.with256bits()
        .encrypt(plain, secretKey: key, nonce: nonce);
    return Uint8List.fromList(<int>[
      ...utf8.encode(_magic),
      ...salt,
      ...nonce,
      ...box.mac.bytes,
      ...box.cipherText,
    ]);
  }

  static Future<Uint8List> decryptBytes(List<int> data, String password) async {
    final magicLen = utf8.encode(_magic).length;
    final minLen = magicLen + _saltLen + _nonceLen + _macLen;
    if (data.length < minLen) throw const FormatException('同步檔不完整');
    if (String.fromCharCodes(data.sublist(0, magicLen)) != _magic) {
      throw const FormatException('這不是加密的同步檔（格式不同）');
    }
    var o = magicLen;
    final salt = data.sublist(o, o += _saltLen);
    final nonce = data.sublist(o, o += _nonceLen);
    final mac = data.sublist(o, o += _macLen);
    final cipher = data.sublist(o);
    final key = await _derive(password, salt);
    try {
      final clear = await AesGcm.with256bits().decrypt(
        SecretBox(cipher, nonce: nonce, mac: Mac(mac)),
        secretKey: key,
      );
      return Uint8List.fromList(clear);
    } catch (_) {
      throw const FormatException('解密失敗：同步密碼不正確或檔案損毀');
    }
  }

  static Future<SecretKey> _derive(String password, List<int> salt) {
    final pbkdf2 = Pbkdf2(
      macAlgorithm: Hmac.sha256(),
      iterations: _iterations,
      bits: 256,
    );
    return pbkdf2.deriveKey(
      secretKey: SecretKey(utf8.encode(password)),
      nonce: salt,
    );
  }

  static Uint8List _random(int n) {
    final r = Random.secure();
    return Uint8List.fromList(List<int>.generate(n, (_) => r.nextInt(256)));
  }
}
