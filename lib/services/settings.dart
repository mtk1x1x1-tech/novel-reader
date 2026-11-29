import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 閱讀器與行為設定
class SettingsService extends ChangeNotifier {
  double fontSize = 20;
  int themeIndex = 0; // 0 白 1 米 2 綠 3 夜
  bool autoDownloadNew = true;

  // 背景更新通知
  bool bgUpdateCheck = true;
  int bgCheckHours = 6; // 1 / 6 / 24

  // 閱讀體驗
  bool keepScreenOn = true; // 閱讀時保持螢幕亮著

  // 僅 Wi-Fi 下載（行動數據時暫停批次下載，避免吃流量）
  bool wifiOnlyDownload = false;

  // 沒有封面時，本地生成「文字封面」（書名＋作者，純離線繪製）
  bool autoCoverFill = true;

  // 書架排序：0 最近閱讀 1 加入時間 2 書名 3 更新時間
  int shelfSortIndex = 0;

  // 章節目錄排序：key = "sourceId:bookKey" → true 表示倒序（每本書各自記住）
  Map<String, bool> chapterOrder = {};

  // 書源管理（進階）：從「探索」隱藏（= 刪除）的書源 id
  List<String> disabledSources = [];

  // 書源顯示名稱覆寫：sourceId → 自訂名稱
  Map<String, String> sourceNames = {};

  bool isSourceDisabled(String id) => disabledSources.contains(id);

  String? sourceName(String id) {
    final n = sourceNames[id];
    return (n == null || n.trim().isEmpty) ? null : n;
  }

  /// 讓外部（雲端同步）在批次修改後存檔
  Future<void> saveSources() => _saveSources();

  Future<void> _saveSources() async {
    final sp = await SharedPreferences.getInstance();
    await sp.setStringList('disabled_sources', disabledSources);
    await sp.setString('source_names', jsonEncode(sourceNames));
  }

  Future<void> disableSource(String id) async {
    if (!disabledSources.contains(id)) disabledSources.add(id);
    notifyListeners();
    await _saveSources();
  }

  Future<void> enableSource(String id) async {
    disabledSources.remove(id);
    notifyListeners();
    await _saveSources();
  }

  /// 改名（空字串 = 還原預設名稱）
  Future<void> setSourceName(String id, String name) async {
    final n = name.trim();
    if (n.isEmpty) {
      sourceNames.remove(id);
    } else {
      sourceNames[id] = n;
    }
    notifyListeners();
    await _saveSources();
  }

  // TTS 語音（null = 系統預設）
  String? ttsVoiceName;
  String? ttsVoiceLocale;

  // TTS 語速（0.2 很慢 ～ 1.0 很快，預設 0.45）
  double ttsRate = 0.45;

  Future<void> load() async {
    final sp = await SharedPreferences.getInstance();
    fontSize = sp.getDouble('font_size') ?? fontSize;
    themeIndex = sp.getInt('theme_index') ?? themeIndex;
    autoDownloadNew = sp.getBool('auto_download_new') ?? autoDownloadNew;
    bgUpdateCheck = sp.getBool('bg_update_check') ?? bgUpdateCheck;
    bgCheckHours = sp.getInt('bg_check_hours') ?? bgCheckHours;
    keepScreenOn = sp.getBool('keep_screen_on') ?? keepScreenOn;
    wifiOnlyDownload = sp.getBool('wifi_only_download') ?? wifiOnlyDownload;
    autoCoverFill = sp.getBool('auto_cover_fill') ?? autoCoverFill;
    shelfSortIndex = sp.getInt('shelf_sort_index') ?? shelfSortIndex;
    final orderJson = sp.getString('chapter_order');
    if (orderJson != null) {
      try {
        final m = jsonDecode(orderJson);
        if (m is Map) {
          chapterOrder = m.map((k, v) => MapEntry('$k', v == true));
        }
      } catch (_) {
        // 忽略損壞的 chapter_order，使用預設值
      }
    }
    ttsVoiceName = sp.getString('tts_voice_name');
    ttsVoiceLocale = sp.getString('tts_voice_locale');
    ttsRate = sp.getDouble('tts_rate') ?? ttsRate;
    notifyListeners();
  }

  Future<void> setFontSize(double v) async {
    fontSize = v.clamp(12, 36);
    notifyListeners();
    final sp = await SharedPreferences.getInstance();
    await sp.setDouble('font_size', fontSize);
  }

  Future<void> setThemeIndex(int v) async {
    themeIndex = v;
    notifyListeners();
    final sp = await SharedPreferences.getInstance();
    await sp.setInt('theme_index', v);
  }

  Future<void> setAutoDownloadNew(bool v) async {
    autoDownloadNew = v;
    notifyListeners();
    final sp = await SharedPreferences.getInstance();
    await sp.setBool('auto_download_new', v);
  }

  Future<void> setBgUpdateCheck(bool v) async {
    bgUpdateCheck = v;
    notifyListeners();
    final sp = await SharedPreferences.getInstance();
    await sp.setBool('bg_update_check', v);
  }

  Future<void> setBgCheckHours(int v) async {
    bgCheckHours = v;
    notifyListeners();
    final sp = await SharedPreferences.getInstance();
    await sp.setInt('bg_check_hours', v);
  }

  Future<void> setKeepScreenOn(bool v) async {
    keepScreenOn = v;
    notifyListeners();
    final sp = await SharedPreferences.getInstance();
    await sp.setBool('keep_screen_on', v);
  }

  Future<void> setWifiOnlyDownload(bool v) async {
    wifiOnlyDownload = v;
    notifyListeners();
    final sp = await SharedPreferences.getInstance();
    await sp.setBool('wifi_only_download', v);
  }

  // ---- 封面 ----

  /// 沒有封面時是否顯示本地生成的「文字封面」
  Future<void> setAutoCoverFill(bool v) async {
    autoCoverFill = v;
    notifyListeners();
    final sp = await SharedPreferences.getInstance();
    await sp.setBool('auto_cover_fill', v);
  }

  /// 讀取某本書的章節目錄排序（true = 倒序）
  bool chapterReversedFor(String key) => chapterOrder[key] ?? false;

  /// 記住某本書的章節目錄排序（只影響那一本）
  Future<void> setChapterReversed(String key, bool v) async {
    chapterOrder[key] = v;
    notifyListeners();
    final sp = await SharedPreferences.getInstance();
    await sp.setString('chapter_order', jsonEncode(chapterOrder));
  }

  /// 批次設定多本書的章節目錄排序（只觸發一次 notifyListeners + 一次寫入）
  Future<void> setChapterOrderBatch(Map<String, bool> map) async {
    chapterOrder.addAll(map);
    notifyListeners();
    final sp = await SharedPreferences.getInstance();
    await sp.setString('chapter_order', jsonEncode(chapterOrder));
  }

  Future<void> setShelfSortIndex(int v) async {
    shelfSortIndex = v;
    notifyListeners();
    final sp = await SharedPreferences.getInstance();
    await sp.setInt('shelf_sort_index', v);
  }

  /// 設定朗讀語音（name = null 表示回到系統預設）
  Future<void> setTtsVoice(String? name, String? locale) async {
    ttsVoiceName = name;
    ttsVoiceLocale = locale;
    notifyListeners();
    final sp = await SharedPreferences.getInstance();
    if (name == null) {
      await sp.remove('tts_voice_name');
      await sp.remove('tts_voice_locale');
    } else {
      await sp.setString('tts_voice_name', name);
      await sp.setString('tts_voice_locale', locale ?? '');
    }
  }

  /// 設定朗讀語速
  Future<void> setTtsRate(double v) async {
    ttsRate = v;
    notifyListeners();
    final sp = await SharedPreferences.getInstance();
    await sp.setDouble('tts_rate', v);
  }
}
