import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_tts/flutter_tts.dart';

import 'settings.dart';

/// 閱讀器的 TTS 朗讀控制器（從 reader_page 抽離：
/// 引擎初始化、逐段朗讀、停滯看門狗、語音清單與試聽）。
///
/// 與 reader 的分工：
/// - 這裡：引擎、播放狀態（[speaking]/[paraIdx]）、段落推進、看門狗、語音載入。
/// - reader：底欄／設定／選聲／長按起點等 UI，呼叫這裡的方法；
///   以 notifyListeners 通知重建（reader addListener→setState），
///   段落高亮與 [_paraKeys] 共用同一個 list（reader 每章重建內容）。
class TtsController extends ChangeNotifier {
  TtsController({
    required this._settings,
    required this._paraKeys,
    required this._onChapterDone,
  });

  final SettingsService _settings;
  final List<GlobalKey> _paraKeys;

  /// 整章朗讀完畢時呼叫（reader 顯示 SnackBar）
  final void Function() _onChapterDone;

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

  /// 系統可用語音（[loadVoices] 第一次呼叫時建立）
  List<Map<String, String>> voices = [];
  bool loadingVoices = false;

  Future<FlutterTts> ensureTts() async {
    final tts = _tts ??= FlutterTts();
    if (!_initialized) {
      _initialized = true;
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
    if (_disposed) return;
    final start =
        _startOverride ?? (paraIdx >= 0 ? paraIdx : currentParagraphIndex());
    _startOverride = null;

    final gen = ++_gen;
    speaking = true;
    _progressSeen = false;
    _lastSignal = DateTime.now();
    notifyListeners();

    final content = paragraphs;

    // 唸完一段就自動接下段（不依賴 await 回來）
    tts.setCompletionHandler(() {
      if (_disposed || gen != _gen || !speaking) return;
      final next = paraIdx + 1;
      if (next < content.length) {
        _speakPara(next, gen);
      } else {
        _finish();
      }
    });
    tts.setErrorHandler((_) {
      if (_disposed || gen != _gen || !speaking) return;
      final next = paraIdx + 1;
      if (next < content.length) {
        _speakPara(next, gen); // 單段失敗就跳過，不中斷整章
      } else {
        _finish();
      }
    });
    tts.setCancelHandler(() {});

    // 停滯偵測：引擎有回報進度卻停住 6 秒 → 視為卡住，跳下一段
    _watchdog?.cancel();
    _watchdog = Timer.periodic(const Duration(seconds: 2), (_) {
      if (_disposed || gen != _gen || !speaking) return;
      if (!_progressSeen) return;
      if (DateTime.now().difference(_lastSignal).inSeconds < 6) return;
      _lastSignal = DateTime.now();
      final next = paraIdx + 1;
      if (next < content.length) {
        _speakPara(next, gen);
      } else {
        _finish();
      }
    });

    _speakPara(start, gen);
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
    _tts?.speak(paragraphs[i]);
  }

  void _finish() {
    _watchdog?.cancel();
    speaking = false;
    paraIdx = -1;
    notifyListeners();
    if (!_disposed) _onChapterDone();
  }

  void stop() {
    _gen++; // 作廢所有等待中的回呼
    _watchdog?.cancel();
    speaking = false;
    _tts?.stop();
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
    _tts?.stop();
    super.dispose();
  }
}