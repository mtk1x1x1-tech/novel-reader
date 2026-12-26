import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_tts/flutter_tts.dart';

import 'settings.dart';
import 'tts_keepalive.dart';

/// 閱讀器的 TTS 朗讀控制器（從 reader_page 抽離：
/// 引擎初始化、逐段朗讀、停滯看門狗、語音清單與試聽、
/// 整章唸完自動接下一章、睡眠計時、背景續播）。
///
/// 與 reader 的分工：
/// - 這裡：引擎、播放狀態（[speaking]/[paraIdx]）、段落推進、看門狗、語音載入、
///   章節結束的續聽決策、睡眠計時。
/// - reader：底欄／設定／選聲／長按起點等 UI，呼叫這裡的方法；
///   以 notifyListeners 通知重建（reader addListener→setState），
///   段落高亮與 [_paraKeys] 共用同一個 list（reader 每章重建內容）。
class TtsController extends ChangeNotifier {
  TtsController({
    required this._settings,
    required this._paraKeys,
    required this._onChapterDone,
    required this._onSleepStop,
  });

  final SettingsService _settings;
  final List<GlobalKey> _paraKeys;

  /// 整章朗讀完畢時呼叫；回傳 true = reader 已載入下一章
  /// （[paragraphs] 已換成新章內容），controller 會自動從下一章第 0 段續唸。
  /// 回傳 false = 沒有下一章或載入失敗 → 停止。
  final Future<bool> Function() _onChapterDone;

  /// 睡眠計時到時（已自動停止朗讀）通知 reader 顯示提示
  final void Function() _onSleepStop;

  /// 目前章的段落（reader 換章時寫入；空＝沒有可讀內容）
  List<String> paragraphs = const [];

  FlutterTts? _tts;
  bool _initialized = false;
  bool _disposed = false;

  /// 是否正在朗讀（UI 主按鍵／浮動停止鍵用）
  bool speaking = false;

  /// 目前唸到的段落（高亮用；-1＝沒有）
  int paraIdx = -1;

  /// 指定起點段落（下一次 toggle 時 consume）
  int? _startOverride;

  int _gen = 0; // 朗讀世代：換代後舊回呼一律作廢
  Timer? _watchdog;
  bool _progressSeen = false;
  DateTime _lastSignal = DateTime.now();

  // ---- 睡眠計時 ----
  /// 倒數剩餘時間（未設定＝null）；UI 用 ValueListenableBuilder 顯示，不用每秒重建整個畫面
  final ValueNotifier<Duration?> sleepRemaining =
      ValueNotifier<Duration?>(null);

  /// 唸完目前章節就停（不自動接下一章）
  bool sleepAtChapterEnd = false;

  Timer? _sleepTick;

  /// 設定睡眠計時：[remaining] 倒數到 0 停止；[endOfChapter] 唸完本章停止。
  /// 兩者皆無＝關閉。
  void setSleepTimer({Duration? remaining, bool endOfChapter = false}) {
    _sleepTick?.cancel();
    _sleepTick = null;
    sleepAtChapterEnd = endOfChapter;
    if (endOfChapter || remaining == null || remaining <= Duration.zero) {
      sleepRemaining.value = null;
      return;
    }
    var left = remaining;
    sleepRemaining.value = left;
    _sleepTick = Timer.periodic(const Duration(seconds: 1), (t) {
      left -= const Duration(seconds: 1);
      if (left <= Duration.zero) {
        t.cancel();
        _sleepTick = null;
        sleepRemaining.value = null;
        final wasSpeaking = speaking;
        if (wasSpeaking) stop();
        if (wasSpeaking && !_disposed) _onSleepStop();
      } else {
        sleepRemaining.value = left;
      }
    });
  }

  /// 取消睡眠計時（倒數與唸完本章都清掉）
  void cancelSleepTimer() {
    _sleepTick?.cancel();
    _sleepTick = null;
    sleepAtChapterEnd = false;
    sleepRemaining.value = null;
  }

  /// 倒數時間顯示（mm:ss；超過一小時 h:mm:ss）
  static String formatSleepRemaining(Duration d) {
    final total = d.inSeconds < 0 ? 0 : d.inSeconds;
    final h = total ~/ 3600;
    final m = (total % 3600) ~/ 60;
    final s = total % 60;
    String two(int n) => n.toString().padLeft(2, '0');
    return h > 0 ? '$h:${two(m)}:${two(s)}' : '${two(m)}:${two(s)}';
  }

  bool get _isIOS => !kIsWeb && defaultTargetPlatform == TargetPlatform.iOS;
  bool get _isAndroid =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.android;

  bool _iosSessionActive = false;

  Future<void> _setIosSession(bool active) async {
    if (!_isIOS) return;
    try {
      await _tts?.setSharedInstance(active);
      _iosSessionActive = active;
    } catch (_) {}
  }

  /// 系統可用語音（[loadVoices] 第一次呼叫時建立）
  List<Map<String, String>> voices = [];
  bool loadingVoices = false;

  Future<FlutterTts> ensureTts() async {
    final tts = _tts ??= FlutterTts();
    if (!_initialized) {
      _initialized = true;
      // 平台音訊設定（只做一次；失敗不影響朗讀）
      try {
        if (_isAndroid) {
          // 導航語音屬性：螢幕關閉／背景時仍走語音播放，與音樂並存時自動壓低音樂
          await tts.setAudioAttributesForNavigation();
        } else if (_isIOS) {
          // 背景／鎖屏續播：playback 類別＋語音模式；由這裡控制 session 開關
          await tts.autoStopSharedSession(false);
          await tts.setIosAudioCategory(
            IosTextToSpeechAudioCategory.playback,
            const [IosTextToSpeechAudioCategoryOptions.duckOthers],
            IosTextToSpeechAudioMode.spokenAudio,
          );
        }
      } catch (_) {}
      try {
        if (await tts.isLanguageAvailable('zh-TW')) {
          await tts.setLanguage('zh-TW');
        } else if (await tts.isLanguageAvailable('zh-CN')) {
          await tts.setLanguage('zh-CN');
        }
      } catch (_) {}
      await tts.setSpeechRate(_settings.ttsRate);
      await tts.awaitSpeakCompletion(false);
      // 記錄發聲進度 → 用來判斷引擎是否卡住
      tts.setProgressHandler((text, start, end, word) {
        _progressSeen = true;
        _lastSignal = DateTime.now();
      });
      // 套用使用者選過的語音（沒選則用系統預設）
      final vName = _settings.ttsVoiceName;
      if (vName != null && vName.isNotEmpty) {
        try {
          await tts.setVoice({
            'name': vName,
            'locale': (_settings.ttsVoiceLocale?.isNotEmpty ?? false)
                ? _settings.ttsVoiceLocale!
                : 'zh-TW',
          });
        } catch (_) {}
      }
    }
    return tts;
  }

  /// 目前閱讀到的段落（依捲動位置；段落 key 與 reader 共用同一個 list）
  int currentParagraphIndex() {
    for (var i = 0; i < _paraKeys.length; i++) {
      final box = _paraKeys[i].currentContext?.findRenderObject();
      if (box is RenderBox) {
        final top = box.localToGlobal(Offset.zero).dy;
        if (top > 72) return i;
      }
    }
    // 都在視窗外（多半是章尾）→ 回最後一個
    var last = 0;
    for (var i = 0; i < _paraKeys.length; i++) {
      if (_paraKeys[i].currentContext != null) last = i;
    }
    return last;
  }

  Future<void> toggle() async {
    if (speaking) {
      stop();
      return;
    }
    if (paragraphs.isEmpty) return;
    final tts = await ensureTts();
    if (_disposed || paragraphs.isEmpty) return;
    final start =
        _startOverride ?? (paraIdx >= 0 ? paraIdx : currentParagraphIndex());
    _startOverride = null;
    _begin(tts, start);
  }

  /// 開始（或續接）朗讀：[start] 是本章段落索引
  void _begin(FlutterTts tts, int start) {
    final gen = ++_gen;
    speaking = true;
    _progressSeen = false;
    _lastSignal = DateTime.now();
    notifyListeners();
    TtsKeepalive.acquire();
    if (_isIOS) unawaited(_setIosSession(true));

    // 唸完一段就自動接下段（不依賴 await 回來；paragraphs/paraIdx 用即時值，
    // 讓跨章續聽時不需重建 handler）
    tts.setCompletionHandler(() {
      if (_disposed || gen != _gen || !speaking) return;
      _advance(gen);
    });
    tts.setErrorHandler((_) {
      if (_disposed || gen != _gen || !speaking) return;
      _advance(gen); // 單段失敗就跳過，不中斷整章
    });
    tts.setCancelHandler(() {});

    // 停滯偵測：引擎有回報進度卻停住 6 秒 → 視為卡住，跳下一段
    _watchdog?.cancel();
    _watchdog = Timer.periodic(const Duration(seconds: 2), (_) {
      if (_disposed || gen != _gen || !speaking) return;
      if (!_progressSeen) return;
      if (DateTime.now().difference(_lastSignal).inSeconds < 6) return;
      _lastSignal = DateTime.now();
      _advance(gen);
    });

    _speakPara(start, gen);
  }

  /// 唸完（或跳過）一段：還有下段就繼續，沒有就結束本章
  void _advance(int gen) {
    if (_disposed || gen != _gen || !speaking) return;
    final next = paraIdx + 1;
    if (next < paragraphs.length) {
      _speakPara(next, gen);
    } else {
      _finish();
    }
  }

  /// 唸第 i 段（gen 不符代表已被新一輪取代）
  void _speakPara(int i, int gen) {
    if (_disposed || gen != _gen || !speaking) return;
    if (i < 0 || i >= paragraphs.length) return;
    _lastSignal = DateTime.now();
    paraIdx = i;
    notifyListeners();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final ctx = i < _paraKeys.length ? _paraKeys[i].currentContext : null;
      if (ctx != null) {
        Scrollable.ensureVisible(ctx,
            alignment: 0.3, duration: const Duration(milliseconds: 200));
      }
    });
    // focus: true → Android 朗讀時請求 audio focus（壓低背景音樂、螢幕關閉仍播出）
    _tts?.speak(paragraphs[i], focus: true);
  }

  Future<void> _finish() async {
    _watchdog?.cancel();
    speaking = false;
    paraIdx = -1;
    TtsKeepalive.release();
    if (_isIOS && _iosSessionActive) unawaited(_setIosSession(false));
    notifyListeners();
    if (_disposed) return;

    // 睡眠計時：唸完本章停 → 不續聽
    if (sleepAtChapterEnd) {
      cancelSleepTimer();
      _onSleepStop();
      return;
    }

    // 整章唸完 → 請 reader 載入下一章；成功就從下一章第 0 段續聽
    final gen = _gen;
    bool cont = false;
    try {
      cont = await _onChapterDone();
    } catch (_) {
      cont = false;
    }
    if (_disposed || gen != _gen) return; // 期間被停止／重開／離開
    if (!cont || paragraphs.isEmpty) return;
    final tts = await ensureTts();
    if (_disposed || gen != _gen) return;
    _begin(tts, 0);
  }

  void stop() {
    _gen++; // 作廢所有等待中的回呼
    _watchdog?.cancel();
    speaking = false;
    _tts?.stop();
    TtsKeepalive.release();
    if (_isIOS && _iosSessionActive) unawaited(_setIosSession(false));
    paraIdx = -1;
    notifyListeners();
  }

  /// 從指定段落開始朗讀（會先停止目前朗讀）
  Future<void> speakFrom(int index) async {
    if (speaking) {
      stop();
      await Future<void>.delayed(const Duration(milliseconds: 150));
    }
    _startOverride = index;
    await toggle();
  }

  // ================= 語音清單 =================

  static const Map<String, String> _localeNames = {
    'zh': '中文',
    'zh-tw': '中文（台灣）',
    'zh-hk': '中文（香港）',
    'zh-mo': '中文（澳門）',
    'zh-cn': '中文（中國）',
    'zh-sg': '中文（新加坡）',
    'en': '英語',
    'en-us': '英語（美國）',
    'en-gb': '英語（英國）',
    'ja': '日語',
    'ko': '韓語',
    'fr': '法語',
    'de': '德語',
    'es': '西班牙語',
    'it': '義大利語',
    'ru': '俄語',
    'pt': '葡萄牙語',
    'th': '泰語',
    'vi': '越南語',
    'id': '印尼語',
    'ms': '馬來語',
    'ar': '阿拉伯語',
    'hi': '印地語',
  };

  /// 語系代碼 → 中文名稱
  String _localeLabel(String locale) {
    final l = locale.toLowerCase().replaceAll('_', '-').trim();
    if (l.isEmpty) return '未知語系';
    final exact = _localeNames[l];
    if (exact != null) return exact;
    final lang = l.split('-').first;
    return _localeNames[lang] ?? locale;
  }

  /// 從語音名稱猜性別（引擎有標示才有）
  String? _genderHint(String name) {
    final n = name.toLowerCase();
    if (n.contains('female')) return '女聲';
    if (n.contains('male')) return '男聲';
    return null;
  }

  /// 系統可用語音（排序＋中文顯示名稱；只載入一次）
  Future<List<Map<String, String>>> loadVoices() async {
    if (voices.isNotEmpty || loadingVoices) return voices;
    loadingVoices = true;
    notifyListeners();
    try {
      final tts = await ensureTts();
      final raw = await tts.getVoices;
      if (raw is List) {
        final list = <Map<String, String>>[];
        for (final v in raw) {
          if (v is Map) {
            final name = '${v['name'] ?? ''}';
            if (name.isEmpty) continue;
            list.add({'name': name, 'locale': '${v['locale'] ?? ''}'});
          }
        }
        // 中文語音排前面，其餘按語系排序
        list.sort((a, b) {
          final az = (a['locale'] ?? '').toLowerCase().startsWith('zh') ? 0 : 1;
          final bz = (b['locale'] ?? '').toLowerCase().startsWith('zh') ? 0 : 1;
          if (az != bz) return az - bz;
          final lc = (a['locale'] ?? '').compareTo(b['locale'] ?? '');
          return lc != 0 ? lc : (a['name'] ?? '').compareTo(b['name'] ?? '');
        });
        // 產生中文顯示名稱（同名者加 #編號）
        final counts = <String, int>{};
        for (final v in list) {
          final base = _localeLabel(v['locale'] ?? '');
          final g = _genderHint(v['name'] ?? '');
          final title = g == null ? base : '$base・$g';
          final n = (counts[title] ?? 0) + 1;
          counts[title] = n;
          v['label'] = n == 1 ? title : '$title #$n';
        }
        voices = list;
      }
    } catch (_) {}
    loadingVoices = false;
    notifyListeners();
    return voices;
  }

  /// 單獨試聽某個語音（不會存入設定）
  Future<void> auditionVoice(Map<String, String> v) async {
    final tts = await ensureTts();
    if (speaking) stop();
    try {
      if (_isIOS) await _setIosSession(true);
      await tts.setVoice(v);
      await Future<void>.delayed(const Duration(milliseconds: 150));
      await tts.speak('你好，我是${v['label'] ?? ''}。');
    } catch (_) {}
  }

  /// 改用系統預設語音（清掉使用者選的語音）
  Future<void> applyDefaultVoice() async {
    final tts = await ensureTts();
    await _settings.setTtsVoice(null, null);
    try {
      if (await tts.isLanguageAvailable('zh-TW')) {
        await tts.setLanguage('zh-TW');
      }
    } catch (_) {}
  }

  /// 套用指定語音（存設定）＋試聽
  Future<void> applyVoice(Map<String, String> picked) async {
    final tts = await ensureTts();
    await _settings.setTtsVoice(picked['name'], picked['locale']);
    try {
      await tts.setVoice(picked);
    } catch (_) {}
    // 試聽
    if (speaking) stop();
    await Future<void>.delayed(const Duration(milliseconds: 250));
    try {
      if (_isIOS) await _setIosSession(true);
      await tts.speak('你好，這是目前的朗讀聲音。');
    } catch (_) {}
  }

  /// 選聲取消後還原成已儲存的語音（試聽可能已改過引擎的語音）
  Future<void> restoreSavedVoice() async {
    final tts = await ensureTts();
    final saved = _settings.ttsVoiceName;
    if (saved == null || saved.isEmpty) return;
    try {
      await tts.setVoice({
        'name': saved,
        'locale': (_settings.ttsVoiceLocale?.isNotEmpty ?? false)
            ? _settings.ttsVoiceLocale!
            : 'zh-TW',
      });
    } catch (_) {}
  }

  @override
  void dispose() {
    _disposed = true;
    _gen++;
    _watchdog?.cancel();
    _sleepTick?.cancel();
    _sleepTick = null;
    _tts?.stop();
    TtsKeepalive.release();
    if (_isIOS && _iosSessionActive) unawaited(_setIosSession(false));
    sleepRemaining.dispose();
    super.dispose();
  }
}
