import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../models/custom_rule.dart';
import '../models/source_def.dart';
import '../models/sync_payload.dart';
import 'custom_source_store.dart';
import 'db.dart';
import 'settings.dart';
import 'source_def_store.dart';
import 'sync_backends.dart';
import 'sync_crypto.dart';
import 'token_store.dart';

/// 雲端同步：把「書庫＋閱讀進度＋書籤＋書源」打包成**加密檔案**，
/// 放到使用者自己的雲端（WebDAV／自選資料夾），多台裝置即可同步。
///
/// 隱私：檔案一律用同步密碼加密（AES-256-GCM），雲端服務商看不到內容。
/// 不同步：Cloudflare cookie、已下載內文（預設）。
class SyncService extends ChangeNotifier {
  final AppDatabase db;
  final SettingsService settings;
  final CustomSourceStore customStore;
  final SourceDefStore defStore;

  SyncService({
    required this.db,
    required this.settings,
    required this.customStore,
    required this.defStore,
  });

  static const _kEnabled = 'sync_enabled';
  static const _kUrl = 'sync_webdav_url';
  static const _kUser = 'sync_webdav_user';
  static const _kFile = 'sync_file_name';
  static const _kChapters = 'sync_include_chapters';
  static const _kSettings = 'sync_include_settings';
  static const _kDeviceId = 'sync_device_id';
  static const _kLastAt = 'sync_last_at';
  static const _kPass = 'sync_password'; // 存加密儲存
  static const _kWebdavPass = 'sync_webdav_password'; // 存加密儲存

  bool enabled = false;
  String webdavUrl = '';
  String webdavUser = '';
  String webdavPassword = '';
  String fileName = 'novel-sync.nsync';
  String syncPassword = '';
  bool syncChapters = true;
  bool syncSettings = false;

  String deviceId = '';
  String deviceName = '';

  int lastSyncAt = 0;
  String lastResult = '';
  bool busy = false;

  /// 密碼是否真的寫進系統加密儲存（false＝重開 App 後會消失）。
  /// 平台加密儲存會靜默失敗，所以存檔後回讀確認，失敗要讓使用者看見。
  bool secretsStored = true;

  /// 設定（WebDAV 帳號／密碼、同步密碼）是否已從磁碟讀完。
  ///
  /// 在 true 之前**不可**儲存：更新版本後第一次開同步頁時，
  /// 若 UI 拿到的還是預設空值又按下任何按鈕，就會把已存的帳密蓋成空白。
  bool loaded = false;

  /// 上次合併時的「衝突／差異」說明（F7：讓使用者看見同步對進度做了什麼）
  List<String> lastMergeNotes = [];

  Future<void> load() async {
    if (loaded) return;
    final sp = await SharedPreferences.getInstance();
    enabled = sp.getBool(_kEnabled) ?? false;
    webdavUrl = sp.getString(_kUrl) ?? '';
    webdavUser = sp.getString(_kUser) ?? '';
    fileName = sp.getString(_kFile) ?? 'novel-sync.nsync';
    syncChapters = sp.getBool(_kChapters) ?? true;
    syncSettings = sp.getBool(_kSettings) ?? false;
    lastSyncAt = sp.getInt(_kLastAt) ?? 0;
    syncPassword = await TokenStore.read(_kPass) ?? '';
    webdavPassword = await TokenStore.read(_kWebdavPass) ?? '';

    deviceId = sp.getString(_kDeviceId) ?? '';
    if (deviceId.isEmpty) {
      final r = Random.secure();
      deviceId = List.generate(8, (_) => r.nextInt(16).toRadixString(16)).join();
      await sp.setString(_kDeviceId, deviceId);
    }
    deviceName = Platform.isIOS ? 'iOS 裝置' : (Platform.isAndroid ? 'Android 裝置' : '桌面裝置');
    loaded = true;
    notifyListeners();
    // 開機時嘗試自動同步（未啟用／未設定時會直接返回）
    autoSyncIfEnabled();
  }

  Future<void> saveConfig() async {
    // 還沒載入完就不寫：否則會用預設空字串把已存的帳號／密碼蓋掉
    //（更新版本後馬上開同步頁最容易中，磁碟上的設定就真的消失了）。
    if (!loaded) return;
    final sp = await SharedPreferences.getInstance();
    await sp.setBool(_kEnabled, enabled);
    await sp.setString(_kUrl, webdavUrl);
    await sp.setString(_kUser, webdavUser);
    await sp.setString(_kFile, fileName);
    await sp.setBool(_kChapters, syncChapters);
    await sp.setBool(_kSettings, syncSettings);
    // 密碼放加密儲存，不放一般偏好設定
    final okSync = await TokenStore.write(_kPass, syncPassword);
    final okDav = await TokenStore.write(_kWebdavPass, webdavPassword);
    secretsStored = okSync && okDav;
    notifyListeners();
  }

  SyncBackend? buildBackend() {
    if (webdavUrl.trim().isEmpty) return null;
    return WebDavBackend(
      baseUrl: webdavUrl,
      username: webdavUser,
      password: webdavPassword,
      fileName: fileName.trim().isEmpty ? 'novel-sync.nsync' : fileName.trim(),
    );
  }

  bool get ready =>
      webdavUrl.trim().isNotEmpty && syncPassword.trim().isNotEmpty;

  // ===================== 打包／套用 =====================

  Future<SyncPayload> buildLocal() async {
    final books = (await db.booksForSync()).map(SyncBook.fromRow).toList();
    final chapters = syncChapters
        ? (await db.chaptersForSync()).map(SyncChapter.fromRow).toList()
        : <SyncChapter>[];
    final bookmarks =
        (await db.bookmarksForSync()).map(SyncBookmark.fromRow).toList();
    return SyncPayload(
      deviceId: deviceId,
      deviceName: deviceName,
      exportedAt: DateTime.now().millisecondsSinceEpoch,
      books: books,
      chapters: chapters,
      bookmarks: bookmarks,
      sources: SyncSources(
        defs: defStore.defs.map((d) => d.toJson()).toList(),
        customRules: customStore.rules.map((r) => r.toJson()).toList(),
        disabled: List<String>.of(settings.disabledSources),
        names: Map<String, String>.of(settings.sourceNames),
      ),
      settings: syncSettings ? _localSettings() : const {},
      chapterOrder: Map<String, bool>.of(settings.chapterOrder),
    );
  }

  Map<String, Object?> _localSettings() => {
        'font_size': settings.fontSize,
        'theme_index': settings.themeIndex,
        'shelf_sort_index': settings.shelfSortIndex,
        'auto_download_new': settings.autoDownloadNew,
        'keep_screen_on': settings.keepScreenOn,
        'tts_rate': settings.ttsRate,
      };

  Future<void> apply(SyncPayload p) async {
    await db.applySyncedBooks(p.books.map((b) => b.toRow()).toList());
    if (syncChapters && p.chapters.isNotEmpty) {
      await db.applySyncedChapters(p.chapters.map((c) => c.toRow()).toList());
    }
    if (p.bookmarks.isNotEmpty) {
      await db.applySyncedBookmarks(p.bookmarks.map((b) => b.toRow()).toList());
    }

    // 書源設定檔 / 自訂書源
    for (final d in p.sources.defs) {
      final def = SourceDef.fromJson(d);
      await defStore.upsert(def); // 不過濾 validate()，保留所有定義
    }
    for (final r in p.sources.customRules) {
      await customStore.upsert(CustomRule.fromJson(r));
    }
    // 隱藏清單與改名：以同步檔為準
    settings.disabledSources
      ..clear()
      ..addAll(p.sources.disabled);
    settings.sourceNames
      ..clear()
      ..addAll(p.sources.names);
    await settings.saveSources();

    // 目錄排序（批次寫入，避免逐筆觸發 notifyListeners）
    if (p.chapterOrder.isNotEmpty) {
      await settings.setChapterOrderBatch(p.chapterOrder);
    }

    // 閱讀器設定（可選）
    if (syncSettings && p.settings.isNotEmpty) {
      final s = p.settings;
      if (s['font_size'] is num) await settings.setFontSize((s['font_size'] as num).toDouble());
      if (s['theme_index'] is num) await settings.setThemeIndex((s['theme_index'] as num).toInt());
      if (s['shelf_sort_index'] is num) {
        await settings.setShelfSortIndex((s['shelf_sort_index'] as num).toInt());
      }
      if (s['auto_download_new'] is bool) {
        await settings.setAutoDownloadNew(s['auto_download_new'] as bool);
      }
      if (s['keep_screen_on'] is bool) {
        await settings.setKeepScreenOn(s['keep_screen_on'] as bool);
      }
      if (s['tts_rate'] is num) await settings.setTtsRate((s['tts_rate'] as num).toDouble());
    }
  }

  // ===================== 同步流程 =====================

  /// 比較本機與雲端對同一本書的狀態，產生人話說明（誰的進度被採用、誰刪了書）。
  /// 合併規則本身不變（last_read_at 較新者勝），只是把結果攤在陽光下。
  List<String> _mergeNotes(SyncPayload local, SyncPayload remote) {
    final notes = <String>[];
    for (final rb in remote.books) {
      SyncBook? lb;
      for (final b in local.books) {
        if (b.key == rb.key) {
          lb = b;
          break;
        }
      }
      final title = lb?.title ?? rb.title;
      if (lb == null) {
        if (!rb.isDeleted) notes.add('《$title》：從雲端加入');
        continue;
      }
      if (rb.isDeleted && !lb.isDeleted) {
        notes.add('《$title》：採用雲端的刪除（此裝置也會移除）');
        continue;
      }
      if (!rb.isDeleted && lb.isDeleted) {
        notes.add('《$title》：本機已刪除（雲端仍存在，合併後會保留刪除）');
        continue;
      }
      final lRead = lb.lastReadAt ?? 0;
      final rRead = rb.lastReadAt ?? 0;
      final lIdx = lb.lastChapterIndex;
      final rIdx = rb.lastChapterIndex;
      if (lRead != rRead && lIdx != rIdx) {
        final lTxt = lIdx >= 0 ? '第 ${lIdx + 1} 章' : '未開始';
        final rTxt = rIdx >= 0 ? '第 ${rIdx + 1} 章' : '未開始';
        if (rRead > lRead) {
          notes.add('《$title》：採用雲端進度（$rTxt），本機原為 $lTxt');
        } else {
          notes.add('《$title》：保留本機進度（$lTxt），雲端為 $rTxt');
        }
      }
    }
    return notes;
  }

  Future<Uint8List> exportBytes() async {
    final payload = await buildLocal();
    return SyncCrypto.encryptBytes(
        utf8.encode(jsonEncode(payload.toJson())), syncPassword);
  }

  /// 忙碌狀態包法：busy 守衛＋「…中…」／「…失敗：…」的 lastResult
  /// 與前後 notifyListeners，匯入與同步兩條流程共用。
  /// [verb] 是動詞（「匯入」／「同步」），字串組出「匯入中…」「同步失敗：…」
  Future<String> _runBusy(String verb, Future<String> Function() op) async {
    if (busy) throw Exception('另一個同步操作正在進行中，請稍候');
    busy = true;
    lastResult = '$verb中…';
    notifyListeners();
    try {
      return await op();
    } catch (e) {
      lastResult = '$verb失敗：$e';
      rethrow;
    } finally {
      busy = false;
      notifyListeners();
    }
  }

  /// 解密 → 解析 → 與本機合併（匯入與同步共用的前半段）。
  /// [local] 由呼叫端先建好傳入（syncNow 要留著算結果文字）。
  Future<(SyncPayload remote, SyncPayload merged)> _decodeAndMerge(
      Uint8List bytes, SyncPayload local) async {
    final plain = await SyncCrypto.decryptBytes(bytes, syncPassword);
    final remote = SyncPayload.fromJson(
        Map<String, Object?>.from(jsonDecode(utf8.decode(plain)) as Map));
    lastMergeNotes = _mergeNotes(local, remote);
    return (remote, SyncPayload.merge(local, remote));
  }

  /// 匯入一個同步檔（手動）：解密 → 合併 → 套用
  Future<String> importBytes(Uint8List bytes) {
    return _runBusy('匯入', () async {
      final local = await buildLocal();
      final (remote, merged) = await _decodeAndMerge(bytes, local);
      await apply(merged);
      final stat = '匯入完成：${remote.books.length} 本書（合併後 ${merged.books.length} 本）';
      lastResult = stat;
      lastSyncAt = DateTime.now().millisecondsSinceEpoch;
      return stat;
    });
  }

  /// 立即同步（WebDAV）：下載 → 解密 → 合併 → 套用 → 重新打包上傳
  Future<String> syncNow() async {
    // 前置檢查放在 busy 之前：沒設定時不碰 busy／lastResult（保留原行為）
    final backend = buildBackend();
    if (backend == null) throw Exception('請先設定 WebDAV 網址');
    if (syncPassword.trim().isEmpty) {
      throw Exception('請先設定同步密碼（用來加密同步檔）');
    }

    return _runBusy('同步', () async {
      final local = await buildLocal();
      SyncPayload merged = local;
      var remoteBooks = 0;

      final bytes = await backend.download();
      if (bytes != null && bytes.isNotEmpty) {
        final (remote, mergedRemote) = await _decodeAndMerge(bytes, local);
        remoteBooks = remote.books.length;
        merged = mergedRemote;
      }

      await apply(merged);
      // 套用後重新打包：以合併結果為準（不用 buildLocal 重建，
      // 避免 syncChapters=false 時把雲端的章節清單覆蓋掉）
      merged.exportedAt = DateTime.now().millisecondsSinceEpoch;
      final encrypted = await SyncCrypto.encryptBytes(
          utf8.encode(jsonEncode(merged.toJson())), syncPassword);
      await backend.upload(encrypted);

      lastSyncAt = DateTime.now().millisecondsSinceEpoch;
      lastResult = '同步完成：本機 ${local.books.length} 本、雲端 $remoteBooks 本，'
          '合併後 ${merged.books.length} 本';
      final sp = await SharedPreferences.getInstance();
      await sp.setInt(_kLastAt, lastSyncAt);
      return lastResult;
    });
  }

  /// 開機／回到前景時自動同步（有節流，失敗不吵使用者）
  Future<void> autoSyncIfEnabled() async {
    if (!enabled || !ready || busy) return;
    final now = DateTime.now().millisecondsSinceEpoch;
    if (now - lastSyncAt < 3 * 60 * 1000) return; // 3 分鐘內已同步過
    try {
      await syncNow();
    } catch (_) {
      // 自動同步失敗不打擾使用者（可在設定頁看上次結果）
    }
  }
}
