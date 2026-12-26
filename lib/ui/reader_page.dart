import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';
import 'package:wakelock_plus/wakelock_plus.dart';

import '../models/models.dart';
import '../services/db.dart';
import '../services/hardware_keys.dart';
import '../services/library_service.dart';
import '../services/settings.dart';
import '../services/tts_controller.dart';
import '../sources/hant.dart';
import '../sources/source_registry.dart';
import 'chapter_drawer.dart';
import 'guards.dart';

/// 閱讀器：離線閱讀、字體縮放、五色+自動主題、點擊切換工具列、
/// 自動捲動、TTS 朗讀（從目前段落開始）、自動記錄進度
class ReaderPage extends StatefulWidget {
  final Book book; // 已在書架上（有 id）
  final List<ChapterRef> chapters;
  final int initialIndex;

  /// 指定 0 起算的段落索引（從書籤跳轉用）；null = 依上次閱讀進度還原
  final int? initialPara;

  const ReaderPage({
    super.key,
    required this.book,
    required this.chapters,
    required this.initialIndex,
    this.initialPara,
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

  final GlobalKey<ScaffoldState> _scaffoldKey = GlobalKey<ScaffoldState>();
  final ScrollController _scroll = ScrollController();
  Timer? _saveTimer;
  bool _restoredInitial = false;

  // ---- 下一章預抓 ----
  Timer? _prefetchTimer;
  int _prefetchGen = 0;

  // ---- 音量鍵／硬體鍵翻頁 ----
  bool _volKeysOn = false;

  /// 全書閱讀進度 0~1（章節位置＋章內捲動比例），給底部進度條用
  final ValueNotifier<double> _progress = ValueNotifier<double>(0.0);

  /// 第一次載入要直接跳到的段落（從書籤進入時用；用完清掉）
  int? _jumpPara;

  /// 目前章節的書籤：段落索引 → 書籤 id（長按選單顯示加入／移除）
  final Map<int, int> _chapBookmarks = {};

  // ---- 自動捲動 ----
  Timer? _autoTimer;
  int _autoSpeed = 0; // 0=關；40/80/160 px/s
  static const _autoSpeeds = [40, 80, 160];
  static const _autoNames = ['慢', '中', '快'];

  // ---- TTS 朗讀 ----
  // 引擎與播放狀態在 TtsController（services/tts_controller.dart）；
  // 這裡只持有它＋段落 keys（高亮與滾動定位共用同一個 list）
  late final TtsController _ttsCtl;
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
    _jumpPara = widget.initialPara;
    _ttsCtl = TtsController(
      settings: _settings,
      paraKeys: _paraKeys,
      onChapterDone: _autoContinueAfterChapter,
      onSleepStop: () {
        if (!mounted) return;
        ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(content: Text('睡眠計時結束，已停止朗讀')));
      },
    );
    _ttsCtl.addListener(() {
      if (mounted) setState(() {});
    });
    _scroll.addListener(_onScroll);
    // 硬體翻頁：Android 音量鍵／藍牙翻頁器走平台通道，方向鍵／PageUp/Down 走鍵盤事件
    HardwareKeys.setHandler(_onVolumeKey);
    HardwareKeyboard.instance.addHandler(_onHardwareKey);
    _volKeysOn = Provider.of<SettingsService>(context, listen: false)
        .volumeKeyPageTurn;
    HardwareKeys.setEnabled(_volKeysOn);
    _loadChapter(_idx);
    // 螢幕常亮
    if (_settings.keepScreenOn) {
      WakelockPlus.enable();
    }
  }

  @override
  void dispose() {
    _stopAutoScroll();
    _prefetchTimer?.cancel();
    _prefetchGen++;
    HardwareKeys.setEnabled(false);
    HardwareKeys.setHandler(null);
    HardwareKeyboard.instance.removeHandler(_onHardwareKey);
    _ttsCtl.dispose();
    _saveTimer?.cancel();
    _scroll.dispose();
    _progress.dispose();
    WakelockPlus.disable();
    // 通知書架更新閱讀進度顯示
    _library.notifyUI();
    super.dispose();
  }

  /// 設定開啟時才啟用音量鍵翻頁（關閉後音量鍵恢復調整音量）
  void _syncVolumeKeys(bool enabled) {
    if (_volKeysOn == enabled) return;
    _volKeysOn = enabled;
    HardwareKeys.setEnabled(enabled);
  }

  void _onVolumeKey(int dir) {
    if (mounted) _pageTurn(dir);
  }

  /// 硬體鍵盤／藍牙翻頁器：方向鍵、PageUp/PageDown、空白鍵
  bool _onHardwareKey(KeyEvent e) {
    if (e is! KeyDownEvent || !_volKeysOn) return false;
    final k = e.logicalKey;
    if (k == LogicalKeyboardKey.arrowLeft ||
        k == LogicalKeyboardKey.arrowUp ||
        k == LogicalKeyboardKey.pageUp) {
      _pageTurn(-1);
      return true;
    }
    if (k == LogicalKeyboardKey.arrowRight ||
        k == LogicalKeyboardKey.arrowDown ||
        k == LogicalKeyboardKey.pageDown ||
        k == LogicalKeyboardKey.space) {
      _pageTurn(1);
      return true;
    }
    return false;
  }

  /// 翻頁：dir < 0 上一頁、dir > 0 下一頁（捲動約 0.9 個畫面，保留一點前文）。
  /// 已在章首／章尾時直接換到上／下一章。
  void _pageTurn(int dir) {
    if (_loading || _content == null) return;
    if (!_scroll.hasClients) return;
    final pos = _scroll.position;
    final max = pos.maxScrollExtent;
    final extent = pos.viewportDimension * 0.9;
    if (dir > 0) {
      if (pos.pixels >= max - 2) {
        _go(1);
        return;
      }
      _scroll.animateTo((pos.pixels + extent).clamp(0.0, max),
          duration: const Duration(milliseconds: 220), curve: Curves.easeOut);
    } else {
      if (pos.pixels <= 2) {
        _go(-1);
        return;
      }
      _scroll.animateTo((pos.pixels - extent).clamp(0.0, max),
          duration: const Duration(milliseconds: 220), curve: Curves.easeOut);
    }
  }

  /// 閒置時先抓下一章存進 DB：翻到下一章（含 TTS 跨章）可以秒開。
  /// 預抓失敗（需 Cloudflare 驗證等）只吞掉，等真的翻到時再走正常流程。
  void _schedulePrefetch(int nextIdx) {
    _prefetchTimer?.cancel();
    final gen = ++_prefetchGen;
    if (nextIdx >= widget.chapters.length) return;
    final bookId = widget.book.id;
    if (bookId == null) return;
    _prefetchTimer = Timer(const Duration(seconds: 2), () async {
      if (!mounted || gen != _prefetchGen) return;
      final ch = widget.chapters[nextIdx];
      try {
        final cached = await _db.getChapterContent(bookId, ch.key);
        if (cached != null) return;
        final source = _registry.byId(widget.book.sourceId);
        final fresh = await source.chapterContent(widget.book.bookKey, ch.key);
        if (!mounted || gen != _prefetchGen) return;
        await _db.saveChapterContent(bookId, ch.key, fresh.paragraphs);
        ch.downloaded = true;
      } catch (_) {
        // 背景預抓失敗不影響閱讀
      }
    });
  }

  void _onScroll() {
    if (!_scroll.hasClients) return;
    _updateProgress();
    // 手動捲動時不與自動捲動衝突（自動捲動本身也會觸發 listener，這裡只做進度保存）
    _saveTimer?.cancel();
    _saveTimer = Timer(const Duration(milliseconds: 400), () {
      _savePosition();
    });
  }

  /// 更新全書進度（目前章節 + 章內捲動比例）／章節位置
  void _updateProgress() {
    final total = widget.chapters.length;
    if (total <= 0) return;
    double frac = 0;
    if (_scroll.hasClients) {
      final max = _scroll.position.maxScrollExtent;
      frac = max > 0 ? (_scroll.offset / max).clamp(0.0, 1.0) : 0.0;
    }
    _progress.value = ((_idx + frac) / total).clamp(0.0, 1.0);
  }

  void _openToc() {
    FocusScope.of(context).unfocus();
    _scaffoldKey.currentState?.openEndDrawer();
  }

  void _pickChapter(int idx) {
    if (idx == _idx) return;
    _loadChapter(idx);
  }

  /// 目前捲動位置在「內容座標」中最靠近畫面上緣的段落 → (段落索引, 段內偏移 0~1)。
  /// 用 RenderAbstractViewport 換算，和字級／主題／螢幕寬度無關。
  (int, double)? _locateParagraph() {
    if (!_scroll.hasClients) return null;
    final pixels = _scroll.position.pixels;
    int? found;
    var frac = 0.0;
    var sawAny = false;
    for (var i = 0; i < _paraKeys.length; i++) {
      final ctx = _paraKeys[i].currentContext;
      if (ctx == null) continue;
      final box = ctx.findRenderObject();
      if (box is! RenderBox || !box.hasSize) continue;
      double top;
      try {
        top = RenderAbstractViewport.of(box).getOffsetToReveal(box, 0.0).offset;
      } catch (_) {
        continue;
      }
      sawAny = true;
      if (top <= pixels + 1.0) {
        found = i;
        final h = box.size.height;
        frac = h > 0 ? ((pixels - top) / h).clamp(0.0, 1.0) : 0.0;
      } else {
        break; // 後面的段落更下面，不用再看
      }
    }
    if (found != null) return (found, frac);
    if (sawAny) return (0, 0.0); // 還在上方標題區
    return null;
  }

  Future<void> _savePosition() async {
    final bookId = widget.book.id;
    if (bookId == null) return;
    final max = _scroll.hasClients ? _scroll.position.maxScrollExtent : 0.0;
    final offset = _scroll.hasClients ? _scroll.position.pixels : 0.0;
    final fraction = max <= 0 ? 0.0 : (offset / max).clamp(0.0, 1.0);
    final loc = _content != null ? _locateParagraph() : null;
    await _library.setReadingPosition(
      bookId,
      _idx,
      fraction,
      para: loc?.$1 ?? -1,
      paraFrac: loc?.$2 ?? 0.0,
    );
  }

  /// 把畫面捲到「第 para 段、段內 frac」。沒有段落資料時退回捲動比例 offsetFrac。
  void _restoreScroll(int? para, double frac, double? offsetFrac) {
    if (!_scroll.hasClients) return;
    final max = _scroll.position.maxScrollExtent;
    var target = (offsetFrac ?? 0.0) * max;
    if (para != null && para >= 0 && para < _paraKeys.length) {
      final ctx = _paraKeys[para].currentContext;
      final box = ctx?.findRenderObject();
      if (box is RenderBox && box.hasSize) {
        try {
          final top =
              RenderAbstractViewport.of(box).getOffsetToReveal(box, 0.0).offset;
          final h = box.size.height;
          target = top + frac.clamp(0.0, 1.0) * h;
        } catch (_) {
          // 無法換算就退回捲動比例
        }
      }
    }
    _scroll.jumpTo(target.clamp(0.0, max));
  }

  Future<void> _loadChapterBookmarks(int bookId, int chapterIdx) async {
    try {
      final bms = await _library.bookmarksOf(bookId);
      if (!mounted) return;
      _chapBookmarks.clear();
      for (final b in bms) {
        if (b.chapterIndex == chapterIdx && b.id != null) {
          _chapBookmarks[b.paraIndex] = b.id!;
        }
      }
    } catch (_) {
      // 書籤讀取失敗不影響閱讀
    }
  }

  /// TTS 唸完整章時呼叫：自動載入下一章，成功回 true（controller 會從第 0 段續唸）
  Future<bool> _autoContinueAfterChapter() async {
    if (!mounted) return false;
    final next = _idx + 1;
    if (next >= widget.chapters.length) {
      ScaffoldMessenger.of(context)
          .showSnackBar(const SnackBar(content: Text('已朗讀完整本書')));
      return false;
    }
    final ok = await _loadChapter(next, autoContinueTts: true);
    if (!ok && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('下一章載入失敗，已停止朗讀')));
    }
    return ok;
  }

  /// 載入第 idx 章；回傳是否成功。
  /// [autoContinueTts] 為 true 時不停止 TTS（跨章續聽用）。
  Future<bool> _loadChapter(int idx, {bool autoContinueTts = false}) async {
    if (idx < 0 || idx >= widget.chapters.length) return false;
    _stopAutoScroll();
    if (!autoContinueTts) _ttsCtl.stop();
    _chapBookmarks.clear();
    setState(() {
      _loading = true;
      _error = null;
      _content = null;
      _idx = idx;
    });
    _updateProgress();
    final ch = widget.chapters[idx];
    final bookId = widget.book.id;
    if (bookId == null) return false;
    try {
      var paragraphs = await _db.getChapterContent(bookId, ch.key);
      if (paragraphs != null && widget.book.sourceId == 'shuba') {
        // 舊版快取的 69書吧內文可能是簡體 → 顯示前補轉繁（新抓的已在書源層轉過）
        paragraphs = [for (final p in paragraphs) Hant.maybeToTraditional(p)];
      }
      if (paragraphs == null) {
        if (!mounted) return false;
        final source = _registry.byId(widget.book.sourceId);
        final fresh = await guarded(
            context, () => source.chapterContent(widget.book.bookKey, ch.key));
        paragraphs = fresh.paragraphs;
        await _db.saveChapterContent(bookId, ch.key, paragraphs);
        ch.downloaded = true;
      }
      final paras = paragraphs;
      if (!mounted) return false;
      _paraKeys.clear();
      for (var i = 0; i < paras.length; i++) {
        _paraKeys.add(GlobalKey());
      }
      _ttsCtl.paragraphs = paras;
      await _loadChapterBookmarks(bookId, idx);
      if (!mounted) return false;
      setState(() => _content = ChapterContent(title: ch.title, paragraphs: paras));

      // 開啟時定位：
      // 1) 從書籤跳轉 → 直接到指定段落
      // 2) 續讀同一章 → 段落索引＋段內偏移（舊資料只有捲動比例時退回 lastOffset）
      // 3) 其他 → 章首
      int? restorePara;
      var restoreFrac = 0.0;
      double? restoreOffset;
      if (idx == widget.initialIndex) {
        if (_jumpPara != null) {
          restorePara = _jumpPara;
          _jumpPara = null;
        } else if (widget.book.lastChapterIndex == idx) {
          if (widget.book.lastPara >= 0) {
            restorePara = widget.book.lastPara;
            restoreFrac = widget.book.lastParaFrac;
          } else if (widget.book.lastOffset > 0) {
            restoreOffset = widget.book.lastOffset;
          }
        }
      }
      final hasRestore =
          restorePara != null || (restoreOffset ?? 0) > 0;
      _restoredInitial = false;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || _restoredInitial) return;
        _restoredInitial = true;
        _restoreScroll(restorePara, restoreFrac, restoreOffset);
        _updateProgress();
      });
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _updateProgress();
      });
      _library.setReadingPosition(
        bookId,
        idx,
        hasRestore ? (restoreOffset ?? 0.0) : 0.0,
        para: restorePara ?? -1,
        paraFrac: restoreFrac,
      );
      _schedulePrefetch(idx + 1);
      return true;
    } catch (e) {
      if (!mounted) return false;
      setState(() => _error = errMsg(e));
      return false;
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

  // ================= 排版設定 =================

  /// 排版設定：字體、行距、段距、左右邊距、音量鍵翻頁
  Future<void> _showLayoutSettings() async {
    final settings = Provider.of<SettingsService>(context, listen: false);
    var lineH = settings.lineHeight;
    var paraGap = settings.paraSpacing;
    var margin = settings.pageMargin;
    await showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (c) => StatefulBuilder(
        builder: (c, setSheet) {
          Widget sliderRow({
            required String label,
            required double value,
            required double min,
            required double max,
            required int divisions,
            required String display,
            required ValueChanged<double> onChanged,
            required ValueChanged<double> onChangeEnd,
          }) {
            return Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: Row(
                children: [
                  SizedBox(width: 64, child: Text(label)),
                  Expanded(
                    child: Slider(
                      value: value.clamp(min, max),
                      min: min,
                      max: max,
                      divisions: divisions,
                      onChanged: onChanged,
                      onChangeEnd: onChangeEnd,
                    ),
                  ),
                  SizedBox(
                    width: 44,
                    child: Text(display, textAlign: TextAlign.right),
                  ),
                ],
              ),
            );
          }

          return SafeArea(
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Padding(
                    padding: EdgeInsets.fromLTRB(16, 0, 16, 8),
                    child: Text('排版設定',
                        style: TextStyle(
                            fontSize: 16, fontWeight: FontWeight.bold)),
                  ),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 0, 16, 4),
                    child: Row(
                      children: [
                        const SizedBox(width: 64, child: Text('字體')),
                        Expanded(
                          child: SegmentedButton<int>(
                            segments: [
                              for (var i = 0;
                                  i < SettingsService.readerFontNames.length;
                                  i++)
                                ButtonSegment(
                                  value: i,
                                  label: Text(
                                      SettingsService.readerFontNames[i]),
                                ),
                            ],
                            selected: {settings.readerFontIndex},
                            onSelectionChanged: (v) async {
                              await settings.setReaderFontIndex(v.first);
                              setSheet(() {});
                            },
                            showSelectedIcon: false,
                          ),
                        ),
                      ],
                    ),
                  ),
                  sliderRow(
                    label: '行距',
                    value: lineH,
                    min: SettingsService.lineHeightMin,
                    max: SettingsService.lineHeightMax,
                    divisions: 12,
                    display: lineH.toStringAsFixed(1),
                    onChanged: (v) => setSheet(() => lineH = v),
                    onChangeEnd: (v) {
                      lineH = v;
                      settings.setLineHeight(v);
                    },
                  ),
                  sliderRow(
                    label: '段距',
                    value: paraGap,
                    min: SettingsService.paraSpacingMin,
                    max: SettingsService.paraSpacingMax,
                    divisions: 12,
                    display: paraGap.round().toString(),
                    onChanged: (v) => setSheet(() => paraGap = v),
                    onChangeEnd: (v) {
                      paraGap = v;
                      settings.setParaSpacing(v);
                    },
                  ),
                  sliderRow(
                    label: '左右邊距',
                    value: margin,
                    min: SettingsService.pageMarginMin,
                    max: SettingsService.pageMarginMax,
                    divisions: 12,
                    display: margin.round().toString(),
                    onChanged: (v) => setSheet(() => margin = v),
                    onChangeEnd: (v) {
                      margin = v;
                      settings.setPageMargin(v);
                    },
                  ),
                  const Divider(height: 16),
                  SwitchListTile(
                    secondary: const Icon(Icons.swap_horiz),
                    title: const Text('音量鍵／硬體鍵翻頁'),
                    subtitle: const Text('Android：音量鍵、藍牙翻頁器、耳機上下首\n'
                        '方向鍵／PageUp／PageDown 皆可翻頁（約 0.9 個畫面）'),
                    isThreeLine: true,
                    value: settings.volumeKeyPageTurn,
                    onChanged: (v) async {
                      await settings.setVolumeKeyPageTurn(v);
                      setSheet(() {});
                    },
                  ),
                  const SizedBox(height: 8),
                ],
              ),
            ),
          );
        },
      ),
    );
  }

  // ================= TTS 設定／選聲 UI =================
  // （引擎與播放狀態在 TtsController；這裡只留 dialog／bottom sheet）

  /// 朗讀設定：聲音、語速、起點
  Future<void> _showTtsSettings() async {
    final tts = await _ttsCtl.ensureTts();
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
              ValueListenableBuilder<Duration?>(
                valueListenable: _ttsCtl.sleepRemaining,
                builder: (c, left, _) {
                  final active = left != null || _ttsCtl.sleepAtChapterEnd;
                  final sub = left != null
                      ? '${TtsController.formatSleepRemaining(left)} 後停止'
                      : (_ttsCtl.sleepAtChapterEnd ? '唸完本章停止' : '關閉');
                  return ListTile(
                    dense: true,
                    leading: Icon(
                      Icons.bedtime_outlined,
                      color: active ? Theme.of(c).colorScheme.primary : null,
                    ),
                    title: const Text('睡眠計時'),
                    subtitle: Text(sub),
                    trailing: const Icon(Icons.chevron_right),
                    onTap: () => Navigator.pop(c, 'sleep'),
                  );
                },
              ),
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
    } else if (action == 'sleep') {
      await _showSleepTimerPicker();
    } else if (action == 'head') {
      await _ttsCtl.speakFrom(0);
    } else if (action == 'here') {
      await _ttsCtl.speakFrom(_ttsCtl.currentParagraphIndex());
    }
  }

  /// 睡眠計時選項：關閉／唸完本章停止／15、30、60 分鐘
  Future<void> _showSleepTimerPicker() async {
    const options = <(String, String)>[
      ('off', '關閉'),
      ('end', '唸完本章停止'),
      ('15', '15 分鐘'),
      ('30', '30 分鐘'),
      ('60', '60 分鐘'),
    ];
    final act = await showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      builder: (c) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Padding(
              padding: EdgeInsets.fromLTRB(16, 0, 16, 4),
              child: Align(
                alignment: Alignment.centerLeft,
                child: Text('睡眠計時',
                    style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
              ),
            ),
            for (final (key, label) in options)
              ListTile(
                dense: true,
                leading: Icon(
                  key == 'off'
                      ? Icons.timer_off_outlined
                      : (key == 'end'
                          ? Icons.menu_book_outlined
                          : Icons.timer_outlined),
                  size: 20,
                ),
                title: Text(label),
                onTap: () => Navigator.pop(c, key),
              ),
            const SizedBox(height: 8),
          ],
        ),
      ),
    );
    if (!mounted || act == null) return;
    switch (act) {
      case 'off':
        _ttsCtl.cancelSleepTimer();
      case 'end':
        _ttsCtl.setSleepTimer(endOfChapter: true);
      case '15':
        _ttsCtl.setSleepTimer(remaining: const Duration(minutes: 15));
      case '30':
        _ttsCtl.setSleepTimer(remaining: const Duration(minutes: 30));
      case '60':
        _ttsCtl.setSleepTimer(remaining: const Duration(minutes: 60));
    }
    final msg = switch (act) {
      'off' => '已關閉睡眠計時',
      'end' => '睡眠計時：唸完本章停止',
      '15' => '睡眠計時：15 分鐘後停止',
      '30' => '睡眠計時：30 分鐘後停止',
      _ => '睡眠計時：60 分鐘後停止',
    };
    ScaffoldMessenger.of(context)
        .showSnackBar(SnackBar(content: Text(msg)));
  }

  /// 長按段落 → 指定朗讀起點，或把這一段加入／移出書籤
  Future<void> _onParaLongPress(int i) async {
    final bookmarked = _chapBookmarks.containsKey(i);
    final act = await showModalBottomSheet<String>(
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
              onTap: () => Navigator.pop(c, 'tts'),
            ),
            ListTile(
              leading: Icon(bookmarked
                  ? Icons.bookmark_remove_outlined
                  : Icons.bookmark_add_outlined),
              title: Text(bookmarked ? '移除這段書籤' : '把這段加入書籤'),
              subtitle: Text('第 ${i + 1} 段'),
              onTap: () => Navigator.pop(c, bookmarked ? 'unbookmark' : 'bookmark'),
            ),
            const SizedBox(height: 8),
          ],
        ),
      ),
    );
    if (!mounted || act == null) return;
    if (act == 'tts') {
      await _ttsCtl.speakFrom(i);
      return;
    }
    final bookId = widget.book.id;
    if (bookId == null) return;
    if (act == 'bookmark') {
      final paras = _content?.paragraphs ?? _ttsCtl.paragraphs;
      final text = i >= 0 && i < paras.length ? paras[i] : '';
      final bm = Bookmark(
        bookId: bookId,
        chapterIndex: _idx,
        chapterTitle: _content?.title ?? widget.chapters[_idx].title,
        paraIndex: i,
        preview: Bookmark.previewOf(text),
      );
      final id = await _library.addBookmark(bm);
      if (!mounted) return;
      setState(() => _chapBookmarks[i] = id);
      ScaffoldMessenger.of(context)
          .showSnackBar(const SnackBar(content: Text('已加入書籤')));
    } else if (act == 'unbookmark') {
      final id = _chapBookmarks.remove(i);
      if (id != null) await _library.removeBookmark(id);
      if (!mounted) return;
      setState(() {});
      ScaffoldMessenger.of(context)
          .showSnackBar(const SnackBar(content: Text('已移除書籤')));
    }
  }

  /// 更換朗讀聲音
  Future<void> _showVoicePicker() async {
    final voices = await _ttsCtl.loadVoices();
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
            if (voices.isEmpty)
              const Padding(
                padding: EdgeInsets.all(24),
                child: Text('系統沒有回報可用語音（可到手機設定安裝語音資料）'),
              )
            else
              Flexible(
                child: ListView.builder(
                  shrinkWrap: true,
                  itemCount: voices.length,
                  itemBuilder: (c, i) {
                    final v = voices[i];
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
                            onPressed: () => _ttsCtl.auditionVoice(v),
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
      await _ttsCtl.restoreSavedVoice();
      return;
    }

    if (picked.isEmpty) {
      await _ttsCtl.applyDefaultVoice();
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(const SnackBar(content: Text('已改用系統預設語音')));
      }
      return;
    }

    await _ttsCtl.applyVoice(picked);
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
    _syncVolumeKeys(settings.volumeKeyPageTurn);
    final brightness = MediaQuery.of(context).platformBrightness;
    final theme = _resolveTheme(settings.themeIndex, brightness);
    final fontSize = settings.fontSize;
    final book = widget.book;

    return Scaffold(
      key: _scaffoldKey,
      backgroundColor: theme.bg,
      endDrawer: ChapterDrawer(
        chapters: widget.chapters,
        currentIndex: _idx,
        onPick: _pickChapter,
      ),
      body: SafeArea(
        child: Stack(
          children: [
            // 主閱讀區（點一下切換工具列）
            GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: _onTapUp,
              child: _buildContent(context, theme, fontSize, settings),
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
                        IconButton(
                          tooltip: '目錄',
                          icon: Icon(Icons.toc, color: theme.fg),
                          onPressed: _openToc,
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
                        // 全書進度：章節位置＋章內捲動比例＋目前段落／總段數
                        ValueListenableBuilder<double>(
                          valueListenable: _progress,
                          builder: (_, v, _) {
                            final total = widget.chapters.length;
                            final nParas = _content?.paragraphs.length ?? 0;
                            final within = total == 0
                                ? 0.0
                                : (v * total - _idx).clamp(0.0, 1.0);
                            final para = nParas == 0
                                ? 0
                                : (within * nParas)
                                        .floor()
                                        .clamp(0, nParas - 1) +
                                    1;
                            return Padding(
                              padding: const EdgeInsets.fromLTRB(8, 4, 8, 2),
                              child: Row(
                                children: [
                                  Expanded(
                                    child: ClipRRect(
                                      borderRadius: BorderRadius.circular(2),
                                      child: LinearProgressIndicator(
                                        value: v,
                                        minHeight: 3,
                                        backgroundColor:
                                            theme.fg.withValues(alpha: 0.12),
                                        color: theme.fg.withValues(alpha: 0.6),
                                      ),
                                    ),
                                  ),
                                  const SizedBox(width: 8),
                                  Text(
                                    '${(v * 100).round()}%・第 ${_idx + 1}/$total 章'
                                    '${nParas > 0 ? '・第 $para/$nParas 段' : ''}',
                                    style: TextStyle(
                                      color: theme.fg.withValues(alpha: 0.75),
                                      fontSize: 11,
                                    ),
                                  ),
                                ],
                              ),
                            );
                          },
                        ),
                        // 章節鍵：第一章 → 【已經是第一章】【目錄】【下一章】
                        //         最後一章 → 【上一章】【目錄】【這是最後一章】
                        Row(
                          children: [
                            Expanded(
                              child: _idx <= 0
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
                            // 中間鍵：開啟目錄抽屜（點章節直接跳章）
                            Expanded(
                              flex: 4,
                              child: _chapterNavButton(
                                theme: theme,
                                label: '目錄',
                                onTap: _openToc,
                              ),
                            ),
                            // 右鍵：有下一章就「下一章」，最後一章顯示提示
                            Expanded(
                              flex: 4,
                              child: _isLastChapter
                                  ? _chapterNavButton(
                                      theme: theme,
                                      label: '這是最後一章',
                                      isHint: true,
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
                              message: _ttsCtl.speaking
                                  ? '停止朗讀'
                                  : '從目前段落開始朗讀',
                              child: Material(
                                color: _ttsCtl.speaking
                                    ? const Color(0xFFD32F2F)
                                    : theme.fg.withValues(alpha: 0.12),
                                shape: const CircleBorder(),
                                child: InkWell(
                                  customBorder: const CircleBorder(),
                                  onTap: _ttsCtl.toggle,
                                  child: Padding(
                                    padding: const EdgeInsets.all(9),
                                    child: Icon(
                                      _ttsCtl.speaking
                                          ? Icons.stop
                                          : Icons.play_arrow,
                                      size: 22,
                                      color: _ttsCtl.speaking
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
                            const SizedBox(width: 4),
                            Expanded(
                              child: Center(
                                child: TextButton.icon(
                                  onPressed: _showLayoutSettings,
                                  icon: Icon(Icons.tune,
                                      size: 18, color: theme.fg),
                                  label: Text('排版',
                                      style: TextStyle(
                                          color: theme.fg, fontSize: 13)),
                                  style: TextButton.styleFrom(
                                    padding: const EdgeInsets.symmetric(
                                        horizontal: 8),
                                    visualDensity: VisualDensity.compact,
                                  ),
                                ),
                              ),
                            ),
                            const SizedBox(width: 4),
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
            if (_ttsCtl.speaking && !_barsVisible)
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
                      onTap: _ttsCtl.stop,
                      child: Padding(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 16, vertical: 10),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            const Icon(Icons.stop,
                                color: Colors.white, size: 18),
                            const SizedBox(width: 6),
                            const Text('停止朗讀',
                                style: TextStyle(
                                    color: Colors.white, fontSize: 13)),
                            ValueListenableBuilder<Duration?>(
                              valueListenable: _ttsCtl.sleepRemaining,
                              builder: (_, left, _) {
                                if (left == null && !_ttsCtl.sleepAtChapterEnd) {
                                  return const SizedBox.shrink();
                                }
                                final txt = left != null
                                    ? TtsController.formatSleepRemaining(left)
                                    : '唸完本章停';
                                return Text('・$txt',
                                    style: const TextStyle(
                                        color: Colors.white70,
                                        fontSize: 12));
                              },
                            ),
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

  Widget _buildContent(BuildContext context,
      ({String name, Color bg, Color fg}) theme, double fontSize,
      SettingsService settings) {
    final fg = theme.fg;
    final lineHeight = settings.lineHeight;
    final paraSpacing = settings.paraSpacing;
    final pageMargin = settings.pageMargin;
    final fontFamily = settings.readerFontFamily;
    final fontFallback = settings.readerFontFallback;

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
              color: fg,
              fontSize: fontSize + 2,
              fontWeight: FontWeight.bold,
              fontFamily: fontFamily,
              fontFamilyFallback: fontFallback),
        ),
      ),
      for (var i = 0; i < content.paragraphs.length; i++)
        Container(
          key: _paraKeys[i],
          color: i == _ttsCtl.paraIdx ? fg.withValues(alpha: 0.12) : null,
          padding: EdgeInsets.only(bottom: paraSpacing),
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onLongPress: () => _onParaLongPress(i),
            child: Text(
              '\u3000\u3000${content.paragraphs[i]}',
              style: TextStyle(
                  color: fg,
                  fontSize: fontSize,
                  height: lineHeight,
                  fontFamily: fontFamily,
                  fontFamilyFallback: fontFallback),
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

    // 一次建好整章（不 lazy）：段落級進度與書籤跳轉要用每一段的 RenderBox，
    // 段落數多也必須全部掛在樹上才量得到位置。
    return SingleChildScrollView(
      controller: _scroll,
      padding: EdgeInsets.symmetric(horizontal: pageMargin),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: children,
      ),
    );
  }
}
