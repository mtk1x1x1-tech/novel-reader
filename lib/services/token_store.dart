import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 憑證儲存：改用平台加密儲存（Android 走 Keystore / EncryptedSharedPreferences），
/// 不再把 cf_clearance 這類通行 token 以明文放在一般偏好設定裡。
///
/// 若裝置上加密儲存不可用（極少數情況），讀寫會失敗且**不會**退回明文；
/// 後果只是下次啟動需要重新通過一次 Cloudflare 驗證。
class TokenStore {
  /// 平台加密儲存：Android 走 Keystore（AES-GCM），iOS 走 Keychain（選項見下）
  ///
  /// Android 的 `resetOnError` 預設是 true：Keystore 只要解不開（換機還原、
  /// 系統升級、演算法變更…）就會**把加密儲存整個清空**。同步密碼與
  /// WebDAV 密碼都存在這裡，被清掉就等於使用者設定無聲消失，所以關掉
  /// 自動清除：讀不到就讀不到，資料留在原處，之後還有機會救回來。
  ///
  /// iOS 不要改 `accessibility`：Keychain 的唯一性是 account＋service＋
  /// access group（不看去哪裡），換了等級舊項目會變成「讀得到、但更新與
  /// 新增都失敗」，反而更容易把密碼弄丟。這裡沿用套件預設值。
  static const _secure = FlutterSecureStorage(
    aOptions: AndroidOptions(
      resetOnError: false,
      migrateWithBackup: true,
    ),
  );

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

  /// 寫入並**回讀確認**。平台加密儲存失敗時不會告訴你（iOS 更新失敗會先
  /// 刪掉舊值、Android Keystore 壞掉會靜默丟棄），所以這裡自己驗一次。
  ///
  /// 回傳 false ＝ 這次只存在記憶體，重開 App 後就沒了。
  static Future<bool> write(String key, String value) async {
    try {
      await _secure.write(key: key, value: value);
      if (value.isEmpty) return true;
      final back = await _secure.read(key: key);
      return back == value;
    } catch (_) {
      return false;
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
