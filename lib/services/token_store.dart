import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 憑證儲存：改用平台加密儲存（Android 走 Keystore / EncryptedSharedPreferences），
/// 不再把 cf_clearance 這類通行 token 以明文放在一般偏好設定裡。
///
/// 若裝置上加密儲存不可用（極少數情況），讀寫會失敗且**不會**退回明文；
/// 後果只是下次啟動需要重新通過一次 Cloudflare 驗證。
class TokenStore {
  /// 用套件預設值：Android 走 Keystore（AES-GCM），iOS 走 Keychain
  static const _secure = FlutterSecureStorage();

  /// 加密儲存的 key（與舊版明文 key 同名，方便一次性搬遷）
  static const _legacyKeys = <String>[
    'http_cookies',
    'http_host_ua',
    'http_cf_ok',
  ];

  /// 把舊版存在 SharedPreferences 的明文憑證搬到加密儲存並刪除明文
  static Future<void> migrateLegacy() async {
    try {
      final sp = await SharedPreferences.getInstance();
      var moved = false;
      for (final k in _legacyKeys) {
        final v = sp.getString(k) ?? sp.getStringList(k)?.join('\u0001');
        if (v == null || v.isEmpty) continue;
        await _secure.write(key: k, value: v);
        await sp.remove(k);
        moved = true;
      }
      if (moved) {
        // 明文已清掉，搬遷完成
      }
    } catch (_) {
      // 搬遷失敗不阻擋啟動（下次再試）
    }
  }

  static Future<String?> read(String key) async {
    try {
      return await _secure.read(key: key);
    } catch (_) {
      return null;
    }
  }

  static Future<void> write(String key, String value) async {
    try {
      await _secure.write(key: key, value: value);
    } catch (_) {
      // 寫不進去時就只保留在記憶體（本次執行仍可用）
    }
  }

  static Future<void> delete(String key) async {
    try {
      await _secure.delete(key: key);
    } catch (_) {}
    // 保險：舊版明文 key 也一併移除
    try {
      final sp = await SharedPreferences.getInstance();
      await sp.remove(key);
    } catch (_) {}
  }
}
