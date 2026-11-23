import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_tts/flutter_tts.dart';
import 'package:provider/provider.dart';
import 'package:wakelock_plus/wakelock_plus.dart';

import '../models/models.dart';
import '../services/db.dart';
import '../services/library_service.dart';
import '../services/settings.dart';
import '../sources/source_registry.dart';
import 'guards.dart';

/// 閱讀器：離線閱讀、字體縮放、五色+自動主題、點擊切換工具列、
/// 自動捲動、TTS 朗讀（從目前段落開始）、自動記錄進度
class ReaderPage extends StatefulWidget {
  final Book book; // 已在書架上（有 id）
  final List<ChapterRef> chapters;
  final int initialIndex;

  const ReaderPage({
    super.key,
    required this.book,
    required this.chapters,
    required this.initialIndex,
  });

  @override
  State<ReaderPage> createState() => _ReaderPageState();
}

class _ReaderPageState extends State<ReaderPage> {
  late int _idx;
  ChapterContent? _content;
  bool _loading = false;
  String? _error;
  bool _barsVisible = false;

  final ScrollController _scroll = ScrollController();
  Timer? _saveTimer;
  bool _restoredInitial = false;

  // ---- 自動捲動 ----
  Timer? _autoTimer;
  int _autoSpeed = 0; // 0=關；40/80/160 px/s
  static const _autoSpeeds = [40, 80, 160];
  static const _autoNames = ['慢', '中', '快'];

  // ---- TTS 朗讀 ----
  FlutterTts? _tts;
  bool _ttsSpeaking = false;
  int _ttsParaIdx = -1;
  int? _ttsStartOverride; // 指定從第幾段開始朗讀
  final List<GlobalKey> _paraKeys = [];

  LibraryService get _library => context.read<LibraryService>();
  AppDatabase get _db => context.read<AppDatabase>();
  SourceRegistry get _registry => context.read<SourceRegistry>();
  /// 回歸測試會讀這裡的原始碼，確認 SettingsService 是用 watch（訂閱）取的。
  /// read 只會取當下值：改了字級/主題不會重建畫面，要重開 App 才看到 → 那是舊 bug。
  SettingsService get _settings => context.watch<SettingsService>();

  static const _themes = [
    (name: '白', bg: Color(0xFFFFFFFF), fg: Color(0xFF212121)),
    (name: '米', bg: Color(0xFFF7F1E3), fg: Color(0xFF5B4636)),
    (name: '綠', bg: Color(0xFFCCE8CF), fg: Color(0xFF2F3A30)),
    (name: '夜', bg: Color(0xFF15171C), fg: Color(0xFFB8BCC2)),
    (name: '純黑', bg: Color(0xFF000000), fg: Color(0xFFA9A9A9)),
    (name: '自動', bg: Color(0xFF000000), fg: Color(0xFFA9A9A9)), // 跟隨系統深淺色
  ];

  ({String name, Color bg, Color fg}) _resolveTheme(int index, Brightness brightness) {
    var t = _themes[index.clamp(0, _themes.length - 1)];
    if (t.name == '自動') {
      t = brightness == Brightness.dark ? _themes[4] : _themes[1];
    }
    return t;
  }

  @override
  void initState() {
    super.initState();
    _idx = widget.initialIndex;
    _scroll.addListener(_onScroll);
    _loadChapter(_idx);
    // 螢幕常亮
    if (_settings.keepScreenOn) {
      WakelockPlus.enable();
    }
  }

  @override
  void dispose() {
    _stopAutoScroll();
    _stopTts();
    _saveTimer?.cancel();
    _scroll.dispose();
    WakelockPlus.disable();
    // 通知書架更新閱讀進度顯示
    _library.notifyUI();
    super.dispose();
  }

  void _onScroll() {
    if (!_scroll.hasClients) return;
    // 手動捲動時不與自動捲動衝突（自動捲動本身也會觸發 listener，這裡只做進度保存）
    _saveTimer?.cancel();
    _saveTimer = Timer(const Duration(milliseconds: 400), () {
      _savePosition();
    });
  }

  Future<void> _savePosition() async {
    final bookId = widget.book.id;
    if (bookId == null) return;
    final max = _scroll.hasClients ? _scroll.position.maxScrollExtent : 0.0;
    final fraction = max <= 0 ? 0.0 : (_scroll.offset / max).clamp(0.0, 1.0);
    await _library.setReadingPosition(bookId, _idx, fraction);
  }

  Future<void> _loadChapter(int idx) async {
    if (idx < 0 || idx >= widget.chapters.length) return;
    _stopAutoScroll();
    _stopTts();
    setState(() {
      _loading = true;
      _error = null;
      _content = null;
      _idx = idx;
    });
    final ch = widget.chapters[idx];
    final bookId = widget.book.id;
    if (bookId == null) return;
    try {
      var paragraphs = await _db.getChapterContent(bookId, ch.key);
      if (paragraphs == null) {
        if (!mounted) return;
        final source = _registry.byId(widget.book.sourceId);
        final fresh = await guarded(
            context, () => source.chapterContent(widget.book.bookKey, ch.key));
        paragraphs = fresh.paragraphs;
        await _db.saveChapterContent(bookId, ch.key, paragraphs);
        ch.downloaded = true;
      }
      final paras = paragraphs;
      if (!mounted) return;
      _paraKeys.clear();
      for (var i = 0; i < paras.length; i++) {
        _paraKeys.add(GlobalKey());
      }
      setState(() => _content = ChapterContent(title: ch.title, paragraphs: paras));
      // 開啟時定位：新章跳頂；續讀同章回到上次位置
      final restore = (idx == widget.initialIndex && widget.book.lastChapterIndex == idx)
          ? widget.book.lastOffset
          : null;
      _restoredInitial = false;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        final max = _scroll.hasClients ? _scroll.position.maxScrollExtent : 0.0;
        if (restore != null && restore > 0 && max > 0 && !_restoredInitial) {
          _restoredInitial = true;
          _scroll.jumpTo((restore * max).clamp(0.0, max));
        } else {
          _scroll.jumpTo(0);
        }
      });
      _library.setReadingPosition(bookId, idx, restore ?? 0);
    } catch (e) {
      if (!mounted) return;
      setState(() => _error = errMsg(e));
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  /// 到底（第一章／最後一章）時，用提示文字取代按鈕
  /// 字級加減鍵：固定 48x48 觸控範圍（iOS/Android 最小建議值），
  /// 有底色圓角讓它看起來就是按鈕，而不是一行散落的圖示。
  /// 字級加減鍵：固定 56x56 觸控區（比 iOS/Android 建議的 48 再大一點，單手拇指好按），
  /// 有底色圓角讓它看起來就是按鈕，而不是一行散落的圖示。
  Widget _fontButton({
    required ({String name, Color bg, Color fg}) theme,
    required IconData icon,
    required String tooltip,
    VoidCallback? onTap,
  }) {
    final enabled = onTap != null;
    final fg = theme.fg.withValues(alpha: enabled ? 1 : 0.28);
    return Tooltip(
      message: tooltip,
      child: Material(
        color: theme.fg.withValues(alpha: enabled ? 0.09 : 0.03),
        borderRadius: BorderRadius.circular(28),
        child: InkWell(
          borderRadius: BorderRadius.circular(28),
          onTap: onTap,
          child: SizedBox(
            width: 56,
            height: 56,
            child: Icon(icon, color: fg, size: 28),
          ),
        ),
      ),
    );
  }

  /// 底欄三個章節鍵：外觀一致；到底時換成灰色不可按（仍佔同寬，不會跳版），
  /// 且文字自動縮小避免像「已經是 最後 一章」那樣斷成兩行。
  Widget _chapterNavButton({
    required ({String name, Color bg, Color fg}) theme,
    required String label,
    VoidCallback? onTap,
    bool isHint = false,
  }) {
    final fg = isHint
        ? theme.fg.withValues(alpha: 0.45)
        : theme.fg.withValues(alpha: 0.9);
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 2),
      child: TextButton(
        onPressed: onTap,
        style: TextButton.styleFrom(
          foregroundColor: fg,
          padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 8),
          minimumSize: const Size(0, 44),
          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
        ),
        child: FittedBox(
          fit: BoxFit.scaleDown,
          child: Text(
            label,
            maxLines: 1,
            softWrap: false,
            style: TextStyle(fontSize: 13, color: fg),
          ),
        ),
      ),
    );
  }

  /// 是否在最後一章（底欄排版用）
  bool get _isLastChapter =>
      widget.chapters.isNotEmpty && _idx >= widget.chapters.length - 1;

  void _go(int delta) {
    final next = _idx + delta;
    if (next < 0 || next >= widget.chapters.length) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text(delta < 0 ? '已經是第一章' : '已經是最後一章')));
      return;
    }
    _loadChapter(next);
  }

  // ================= 點擊區 =================

  /// 點畫面任何地方 = 顯示／收合工具列。
  /// （以前左右 1/3 是上／下一章，太容易誤觸，已移除；
  ///   換章請用底欄的「上一章／下一章」按鈕。）
  void _onTapUp() {
    setState(() => _barsVisible = !_barsVisible);
  }

  // ================= 自動捲動 =================

  void _toggleAutoScroll() {
    if (_autoTimer != null) {
      _stopAutoScroll();
      return;
    }
    _startAutoScroll(0);
  }

  void _startAutoScroll(int speedIdx) {
    _autoTimer?.cancel();
    _autoSpeed = _autoSpeeds[speedIdx];
    var level = speedIdx;
    _autoTimer = Timer.periodic(const Duration(milliseconds: 100), (_) {
      if (!_scroll.hasClients) return;
      final pos = _scroll.position;
      final next = _scroll.offset + _autoSpeed / 10;
      if (next >= pos.maxScrollExtent) {
        // 捲到底 → 自動進下一章
        _stopAutoScroll();
        _savePosition();
        _go(1);
        return;
      }
      _scroll.jumpTo(next);
    });
    setState(() => _autoLevel = level);
  }

  int _autoLevel = 0;

  void _stopAutoScroll() {
    _autoTimer?.cancel();
    _autoTimer = null;
    if (mounted) setState(() { _autoSpeed = 0; _autoLevel = 0; });
  }

  // ================= TTS 朗讀 =================

  bool _ttsInitialized = false;

  Future<FlutterTts> _ensureTts() async {
    final tts = _tts ??= FlutterTts();
    if (!_ttsInitialized) {
      _ttsInitialized = true;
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
        _ttsProgressSeen = true;
        _ttsLastSignal = DateTime.now();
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

  /// 目前閱讀到的段落（依捲動位置）
  int _currentParagraphIndex() {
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

  int _ttsGen = 0; // 朗讀世代：換代後舊回呼一律作廢
  Timer? _ttsWatchdog;
  bool _ttsProgressSeen = false;
  DateTime _ttsLastSignal = DateTime.now();

  Future<void> _toggleTts() async {
    if (_ttsSpeaking) {
      _stopTts();
      return;
    }
    final content = _content;
    if (content == null || content.paragraphs.isEmpty) return;
    final tts = await _ensureTts();
    final start = _ttsStartOverride ??
        (_ttsParaIdx >= 0 ? _ttsParaIdx : _currentParagraphIndex());
    _ttsStartOverride = null;

    final gen = ++_ttsGen;
    _ttsSpeaking = true;
    _ttsProgressSeen = false;
    _ttsLastSignal = DateTime.now();
    setState(() {});

    // 唸完一段就自動接下段（不依賴 await 回來）
    tts.setCompletionHandler(() {
      if (!mounted || gen != _ttsGen || !_ttsSpeaking) return;
      final next = _ttsParaIdx + 1;
      if (next < content.paragraphs.length) {
        _speakPara(next, gen);
      } else {
        _finishTts();
      }
    });
    tts.setErrorHandler((_) {
      if (!mounted || gen != _ttsGen || !_ttsSpeaking) return;
      final next = _ttsParaIdx + 1;
      if (next < content.paragraphs.length) {
        _speakPara(next, gen); // 單段失敗就跳過，不中斷整章
      } else {
        _finishTts();
      }
    });
    tts.setCancelHandler(() {});

    // 停滯偵測：引擎有回報進度卻停住 6 秒 → 視為卡住，跳下一段
    _ttsWatchdog?.cancel();
    _ttsWatchdog = Timer.periodic(const Duration(seconds: 2), (_) {
      if (!mounted || gen != _ttsGen || !_ttsSpeaking) return;
      if (!_ttsProgressSeen) return;
      if (DateTime.now().difference(_ttsLastSignal).inSeconds < 6) return;
      _ttsLastSignal = DateTime.now();
      final next = _ttsParaIdx + 1;
      if (next < content.paragraphs.length) {
        _speakPara(next, gen);
      } else {
        _finishTts();
      }
    });

    _speakPara(start, gen);
  }

  /// 唸第 i 段（gen 不符代表已被新一輪取代）
  void _speakPara(int i, int gen) {
    if (!mounted || gen != _ttsGen || !_ttsSpeaking) return;
    final content = _content;
    if (content == null || i < 0 || i >= content.paragraphs.length) return;
    _ttsLastSignal = DateTime.now();
    setState(() => _ttsParaIdx = i);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final ctx = i < _paraKeys.length ? _paraKeys[i].currentContext : null;
      if (ctx != null) {
        Scrollable.ensureVisible(ctx,
            alignment: 0.3, duration: const Duration(milliseconds: 200));
      }
    });
    _tts?.speak(content.paragraphs[i]);
  }

  void _finishTts() {
    _ttsWatchdog?.cancel();
    _ttsSpeaking = false;
    if (!mounted) return;
    setState(() => _ttsParaIdx = -1);
    ScaffoldMessenger.of(context)
        .showSnackBar(const SnackBar(content: Text('本章朗讀完畢')));
  }

  void _stopTts() {
    _ttsGen++; // 作廢所有等待中的回呼
    _ttsWatchdog?.cancel();
    _ttsSpeaking = false;
    _tts?.stop();
    if (mounted) setState(() => _ttsParaIdx = -1);
  }

  /// 朗讀設定：聲音、語速、起點
  Future<void> _showTtsSettings() async {
    final tts = await _ensureTts();
    if (!mounted) return;
    const rates = <double>[0.3, 0.45, 0.6, 0.8, 1.0];
    const labels = <String>['慢', '正常', '快', '很快', '最快'];

    final action = await showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      builder: (c) => SafeArea(
        child: StatefulBuilder(
          builder: (c, setSheet) => Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Padding(
                padding: EdgeInsets.fromLTRB(16, 0, 16, 4),
                child: Align(
                  alignment: Alignment.centerLeft,
                  child: Text('朗讀設定',
                      style: TextStyle(
                          fontSize: 16, fontWeight: FontWeight.bold)),
                ),
              ),
              ListTile(
                dense: true,
                leading: const Icon(Icons.record_voice_over_outlined),
                title: const Text('聲音'),
                subtitle: Text(_settings.ttsVoiceName ?? '系統預設'),
                trailing: const Icon(Icons.chevron_right),
                onTap: () => Navigator.pop(c, 'voice'),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 6, 16, 2),
                child: Align(
                  alignment: Alignment.centerLeft,
                  child: Text('語速',
                      style: TextStyle(
                          fontSize: 13, color: Colors.grey.shade600)),
                ),
              ),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 12),
                child: Wrap(
                  spacing: 8,
                  children: [
                    for (var i = 0; i < rates.length; i++)
                      ChoiceChip(
                        label: Text(labels[i]),
                        selected: (_settings.ttsRate - rates[i]).abs() < 0.001,
                        onSelected: (_) async {
                          await _settings.setTtsRate(rates[i]);
                          try {
                            await tts.setSpeechRate(rates[i]);
                          } catch (_) {}
                          setSheet(() {});
                        },
                      ),
                  ],
                ),
              ),
              const Divider(height: 16),
              ListTile(
                dense: true,
                leading: const Icon(Icons.vertical_align_top),
                title: const Text('從本章開頭朗讀'),
                onTap: () => Navigator.pop(c, 'head'),
              ),
              ListTile(
                dense: true,
                leading: const Icon(Icons.my_location),
                title: const Text('從目前畫面位置朗讀'),
                subtitle: const Text('也可長按任一段落指定起點'),
                onTap: () => Navigator.pop(c, 'here'),
              ),
              const SizedBox(height: 8),
            ],
          ),
        ),
      ),
    );

    if (!mounted) return;
    if (action == 'voice') {
      await _showVoicePicker();
    } else if (action == 'head') {
      await _speakFromPara(0);
    } else if (action == 'here') {
      await _speakFromPara(_currentParagraphIndex());
    }
  }

  /// 從指定段落開始朗讀（會先停止目前朗讀）
  Future<void> _speakFromPara(int index) async {
    if (_ttsSpeaking) {
      _stopTts();
      await Future<void>.delayed(const Duration(milliseconds: 150));
    }
    _ttsStartOverride = index;
    await _toggleTts();
  }

  /// 長按段落 → 指定朗讀起點
  Future<void> _onParaLongPress(int i) async {
    final ok = await showModalBottomSheet<bool>(
      context: context,
      showDragHandle: true,
      builder: (c) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              leading: const Icon(Icons.play_circle_outline),
              title: const Text('從這裡開始朗讀'),
              subtitle: Text('第 ${i + 1} 段'),
              onTap: () => Navigator.pop(c, true),
            ),
            const SizedBox(height: 8),
          ],
        ),
      ),
    );
    if (ok == true) await _speakFromPara(i);
  }

  /// 系統可用語音（第一次開啟選單時載入）
  List<Map<String, String>> _voices = [];
  bool _loadingVoices = false;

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

  /// 單獨試聽某個語音（不會存入設定）
  Future<void> _auditionVoice(Map<String, String> v) async {
    final tts = await _ensureTts();
    if (_ttsSpeaking) _stopTts();
    try {
      await tts.setVoice(v);
      await Future<void>.delayed(const Duration(milliseconds: 150));
      await tts.speak('你好，我是${v['label'] ?? ''}。');
    } catch (_) {}
  }

  /// 更換朗讀聲音
  Future<void> _showVoicePicker() async {
    final tts = await _ensureTts();
    if (_voices.isEmpty && !_loadingVoices) {
      _loadingVoices = true;
      try {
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
          _voices = list;
        }
      } catch (_) {}
      _loadingVoices = false;
    }
    if (!mounted) return;

    final picked = await showModalBottomSheet<Map<String, String>?>(
      context: context,
      showDragHandle: true,
      builder: (c) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Padding(
              padding: EdgeInsets.fromLTRB(16, 0, 16, 8),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('選擇朗讀聲音',
                      style:
                          TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
                  SizedBox(height: 3),
                  Text('系統不一定提供男／女標示，可按右側喇叭試聽',
                      style: TextStyle(fontSize: 11, color: Colors.grey)),
                ],
              ),
            ),
            if (_voices.isEmpty)
              const Padding(
                padding: EdgeInsets.all(24),
                child: Text('系統沒有回報可用語音（可到手機設定安裝語音資料）'),
              )
            else
              Flexible(
                child: ListView.builder(
                  shrinkWrap: true,
                  itemCount: _voices.length,
                  itemBuilder: (c, i) {
                    final v = _voices[i];
                    final sel = v['name'] == _settings.ttsVoiceName;
                    return ListTile(
                      dense: true,
                      selected: sel,
                      leading: Icon(
                        (v['locale'] ?? '').toLowerCase().startsWith('zh')
                            ? Icons.record_voice_over
                            : Icons.volume_up_outlined,
                        size: 20,
                      ),
                      title: Text(v['label'] ?? v['name'] ?? '',
                          maxLines: 1, overflow: TextOverflow.ellipsis),
                      subtitle: Text(
                        '${v['locale'] ?? '-'}　${v['name'] ?? ''}',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(fontSize: 11),
                      ),
                      trailing: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          IconButton(
                            tooltip: '試聽',
                            visualDensity: VisualDensity.compact,
                            icon: const Icon(Icons.volume_up_outlined, size: 20),
                            onPressed: () => _auditionVoice(v),
                          ),
                          if (sel) const Icon(Icons.check, size: 18),
                        ],
                      ),
                      onTap: () => Navigator.pop(c, v),
                    );
                  },
                ),
              ),
            const Divider(height: 1),
            ListTile(
              leading: const Icon(Icons.settings_backup_restore),
              title: const Text('系統預設語音'),
              onTap: () => Navigator.pop(c, <String, String>{}),
            ),
            const SizedBox(height: 8),
          ],
        ),
      ),
    );
    if (picked == null || !mounted) {
      // 取消了（可能剛才試聽過）→ 還原成已儲存的語音
      final saved = _settings.ttsVoiceName;
      if (saved != null && saved.isNotEmpty) {
        try {
          await tts.setVoice({
            'name': saved,
            'locale': (_settings.ttsVoiceLocale?.isNotEmpty ?? false)
                ? _settings.ttsVoiceLocale!
                : 'zh-TW',
          });
        } catch (_) {}
      }
      return;
    }

    if (picked.isEmpty) {
      await _settings.setTtsVoice(null, null);
      try {
        if (await tts.isLanguageAvailable('zh-TW')) {
          await tts.setLanguage('zh-TW');
        }
      } catch (_) {}
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(const SnackBar(content: Text('已改用系統預設語音')));
      }
      return;
    }

    await _settings.setTtsVoice(picked['name'], picked['locale']);
    try {
      await tts.setVoice(picked);
    } catch (_) {}
    // 試聽
    if (_ttsSpeaking) _stopTts();
    await Future<void>.delayed(const Duration(milliseconds: 250));
    try {
      await tts.speak('你好，這是目前的朗讀聲音。');
    } catch (_) {}
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text('已切換：${picked['label'] ?? picked['name']}')));
    }
  }

  // ================= UI =================

  @override
  Widget build(BuildContext context) {
    // 用 watch（不是 read）：設定被改時（字級、主題…）這個畫面要立刻重建，
    // 否則按了字級加減只有存檔生效，要重開 App 才看到變化。
    final settings = context.watch<SettingsService>();
    final brightness = MediaQuery.of(context).platformBrightness;
    final theme = _resolveTheme(settings.themeIndex, brightness);
    final fontSize = settings.fontSize;
    final book = widget.book;

    return Scaffold(
      backgroundColor: theme.bg,
      body: SafeArea(
        child: Stack(
          children: [
            // 主閱讀區（點一下切換工具列）
            GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: _onTapUp,
              child: _buildContent(context, theme, fontSize),
            ),
            // 頂欄
            Positioned(
              left: 0, right: 0, top: 0,
              child: IgnorePointer(
                ignoring: !_barsVisible,
                child: AnimatedOpacity(
                  opacity: _barsVisible ? 1 : 0,
                  duration: const Duration(milliseconds: 150),
                  child: Container(
                    color: theme.bg,
                    child: Row(
                      children: [
                        IconButton(
                          icon: Icon(Icons.arrow_back, color: theme.fg),
                          onPressed: () => Navigator.of(context).pop(),
                        ),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(book.title,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                      color: theme.fg,
                                      fontSize: 14,
                                      fontWeight: FontWeight.w600)),
                              Text(
                                _content?.title ?? '',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(color: theme.fg, fontSize: 12),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
            // 底欄
            Positioned(
              left: 0, right: 0, bottom: 0,
              child: IgnorePointer(
                ignoring: !_barsVisible,
                child: AnimatedOpacity(
                  opacity: _barsVisible ? 1 : 0,
                  duration: const Duration(milliseconds: 150),
                  child: Container(
                    color: theme.bg,
                    padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 4),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        // 章節鍵：第一章 → 【已經是第一章】【回到目錄】【下一章】
                        //         最後一章 → 【上一章】【這是最後一章】【回到目錄】
                        Row(
                          children: [
                            Expanded(
                              child: _isLastChapter
                                  ? _chapterNavButton(
                                      theme: theme,
                                      label: '上一章',
                                      onTap: () => _go(-1),
                                    )
                                  : _idx <= 0
                                      ? _chapterNavButton(
                                          theme: theme,
                                          label: '已經是第一章',
                                          isHint: true,
                                        )
                                      : _chapterNavButton(
                                          theme: theme,
                                          label: '上一章',
                                          onTap: () => _go(-1),
                                        ),
                            ),
                            // 中間鍵：最後一章時是「這是最後一章」的提示文字，
                            // 其餘情況是「回到目錄」
                            Expanded(
                              flex: _isLastChapter ? 5 : 4,
                              child: _isLastChapter
                                  ? _chapterNavButton(
                                      theme: theme,
                                      label: '這是最後一章',
                                      isHint: true,
                                    )
                                  : _chapterNavButton(
                                      theme: theme,
                                      label: '回到目錄',
                                      onTap: () =>
                                          Navigator.of(context).pop(),
                                    ),
                            ),
                            // 右鍵：最後一章時是「回到目錄」，其餘是「下一章」
                            Expanded(
                              flex: 4,
                              child: _isLastChapter
                                  ? _chapterNavButton(
                                      theme: theme,
                                      label: '回到目錄',
                                      onTap: () =>
                                          Navigator.of(context).pop(),
                                    )
                                  : _chapterNavButton(
                                      theme: theme,
                                      label: '下一章',
                                      onTap: () => _go(1),
                                    ),
                            ),
                            // 自動捲動
                            TextButton.icon(
                              onPressed: _toggleAutoScroll,
                              icon: Icon(
                                _autoTimer != null
                                    ? Icons.pause_circle_outline
                                    : Icons.play_circle_outline,
                                size: 20,
                                color: theme.fg,
                              ),
                              label: Text(
                                _autoTimer != null
                                    ? '自動${_autoNames[_autoLevel]}'
                                    : '自動',
                                style: TextStyle(color: theme.fg),
                              ),
                            ),
                            // 朗讀主按鍵（圓形、明顯）
                            Tooltip(
                              message: _ttsSpeaking
                                  ? '停止朗讀'
                                  : '從目前段落開始朗讀',
                              child: Material(
                                color: _ttsSpeaking
                                    ? const Color(0xFFD32F2F)
                                    : theme.fg.withValues(alpha: 0.12),
                                shape: const CircleBorder(),
                                child: InkWell(
                                  customBorder: const CircleBorder(),
                                  onTap: _toggleTts,
                                  child: Padding(
                                    padding: const EdgeInsets.all(9),
                                    child: Icon(
                                      _ttsSpeaking
                                          ? Icons.stop
                                          : Icons.play_arrow,
                                      size: 22,
                                      color: _ttsSpeaking
                                          ? Colors.white
                                          : theme.fg,
                                    ),
                                  ),
                                ),
                              ),
                            ),
                            // 朗讀設定（聲音／語速／起點）
                            IconButton(
                              tooltip: '朗讀設定：聲音、語速、起點',
                              visualDensity: VisualDensity.compact,
                              icon: Icon(Icons.graphic_eq,
                                  size: 20, color: theme.fg),
                              onPressed: _showTtsSettings,
                            ),
                          ],
                        ),
                        Row(
                          children: [
                            // 字級加減：放大成 56x56 觸控圓鈕，避免太窄按不到
                            _fontButton(
                              theme: theme,
                              icon: Icons.remove,
                              tooltip: '字級縮小',
                              onTap: fontSize > 12
                                  ? () => _settings.setFontSize(fontSize - 1)
                                  : null,
                            ),
                            SizedBox(
                              width: 40,
                              child: Text('${fontSize.round()}',
                                  textAlign: TextAlign.center,
                                  style: TextStyle(
                                      color: theme.fg,
                                      fontSize: 15,
                                      fontWeight: FontWeight.w600)),
                            ),
                            _fontButton(
                              theme: theme,
                              icon: Icons.add,
                              tooltip: '字級放大',
                              onTap: fontSize < 32
                                  ? () => _settings.setFontSize(fontSize + 1)
                                  : null,
                            ),
                            const Spacer(),
                            Text('第 ${_idx + 1} / ${widget.chapters.length} 章',
                                style: TextStyle(color: theme.fg, fontSize: 12)),
                            const Spacer(),
                            TextButton(
                              onPressed: () => _settings
                                  .setThemeIndex((_settings.themeIndex + 1) % _themes.length),
                              child: Text(theme.name == '自動' ? '自動' : theme.name),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
            // 朗讀中（工具列收起時）顯示浮動停止鍵
            if (_ttsSpeaking && !_barsVisible)
              Positioned(
                bottom: 28,
                left: 0,
                right: 0,
                child: Center(
                  child: Material(
                    color: Colors.black.withValues(alpha: 0.82),
                    borderRadius: BorderRadius.circular(24),
                    child: InkWell(
                      borderRadius: BorderRadius.circular(24),
                      onTap: _stopTts,
                      child: const Padding(
                        padding:
                            EdgeInsets.symmetric(horizontal: 16, vertical: 10),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(Icons.stop, color: Colors.white, size: 18),
                            SizedBox(width: 6),
                            Text('停止朗讀',
                                style: TextStyle(
                                    color: Colors.white, fontSize: 13)),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _buildContent(
      BuildContext context, ({String name, Color bg, Color fg}) theme, double fontSize) {
    final fg = theme.fg;

    if (_loading && _content == null) {
      return Center(child: CircularProgressIndicator(color: fg));
    }
    if (_error != null) {
      return Center(
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Padding(
              padding: const EdgeInsets.all(24),
              child: Text(_error!,
                  textAlign: TextAlign.center,
                  style: TextStyle(color: fg, fontSize: 14)),
            ),
            FilledButton(
              onPressed: () => _loadChapter(_idx),
              child: const Text('重試'),
            ),
          ],
        ),
      );
    }
    final content = _content;
    if (content == null) return const SizedBox.shrink();

    final children = <Widget>[
      Padding(
        padding: const EdgeInsets.only(top: 40, bottom: 16),
        child: Text(
          content.title,
          style: TextStyle(
              color: fg, fontSize: fontSize + 2, fontWeight: FontWeight.bold),
        ),
      ),
      for (var i = 0; i < content.paragraphs.length; i++)
        Container(
          key: _paraKeys[i],
          color: i == _ttsParaIdx ? fg.withValues(alpha: 0.12) : null,
          padding: const EdgeInsets.only(bottom: 10),
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onLongPress: () => _onParaLongPress(i),
            child: Text(
              '\u3000\u3000${content.paragraphs[i]}',
              style: TextStyle(color: fg, fontSize: fontSize, height: 1.7),
            ),
          ),
        ),
      const SizedBox(height: 24),
      Row(
        mainAxisAlignment: MainAxisAlignment.spaceEvenly,
        children: [
          OutlinedButton(
            onPressed: () => _go(-1),
            style: OutlinedButton.styleFrom(foregroundColor: fg),
            child: const Text('上一章'),
          ),
          OutlinedButton(
            onPressed: () => _go(1),
            style: OutlinedButton.styleFrom(foregroundColor: fg),
            child: const Text('下一章'),
          ),
        ],
      ),
      Padding(
        padding: const EdgeInsets.all(16),
        child: Text(
          '第 ${_idx + 1} / ${widget.chapters.length} 章',
          textAlign: TextAlign.center,
          style: TextStyle(color: fg, fontSize: 12),
        ),
      ),
      const SizedBox(height: 80),
    ];

    return ListView.builder(
      controller: _scroll,
      padding: const EdgeInsets.symmetric(horizontal: 18),
      itemCount: children.length,
      itemBuilder: (_, i) => children[i],
    );
  }
}
