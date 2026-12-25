import 'dart:async';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:wakelock_plus/wakelock_plus.dart';

import '../models/models.dart';
import '../services/db.dart';
import '../services/library_service.dart';
import '../services/settings.dart';
import '../services/tts_controller.dart';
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
    _ttsCtl = TtsController(
      settings: _settings,
      paraKeys: _paraKeys,
      onChapterDone: () {
        if (mounted) {
          ScaffoldMessenger.of(context)
              .showSnackBar(const SnackBar(content: Text('本章朗讀完畢')));
        }
      },
    );
    _ttsCtl.addListener(() {
      if (mounted) setState(() {});
    });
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
    _ttsCtl.dispose();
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
    _ttsCtl.stop();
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
      _ttsCtl.paragraphs = paras;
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
      await _ttsCtl.speakFrom(0);
    } else if (action == 'here') {
      await _ttsCtl.speakFrom(_ttsCtl.currentParagraphIndex());
    }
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
    if (ok == true) await _ttsCtl.speakFrom(i);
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
          color: i == _ttsCtl.paraIdx ? fg.withValues(alpha: 0.12) : null,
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
