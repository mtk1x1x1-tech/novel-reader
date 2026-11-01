import 'dart:async';
import 'dart:math';

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter/foundation.dart';

import '../l10n/strings.dart';
import '../models/models.dart';
import '../sources/source_registry.dart';
import '../services/http_service.dart';
import 'db.dart';
import 'settings.dart';

class _Task {
  final Book book;
  final ChapterRef chapter;
  _Task(this.book, this.chapter);
}

/// 批次下載管理器（含「防封鎖」節流）
///
/// 節流策略：
/// - 同時只跑 2 條 worker
/// - 每個請求之間至少間隔 [gapSeconds] 秒，並加上 0.3～1.0 秒隨機抖動
///   （固定節奏反而更像爬蟲）
/// - 遇到 403／429／限流字樣 → 全域冷卻 20→40→80→160→320→600 秒（指數退避），
///   同時把間隔再拉長一倍（最多 6 秒／章），冷卻結束自動續傳同一章
/// - 手動「續傳」會清掉冷卻並重置退避
class DownloadManager extends ChangeNotifier {
  final AppDatabase _db;
  final SourceRegistry _sources;
  final SettingsService? _settings;

  DownloadManager(this._db, this._sources, [this._settings]);

  /// bookId -> 狀態
  final Map<int, DownloadState> states = {};

  final List<_Task> _queue = [];
  final Set<int> _paused = {};
  final Set<int> _cancelled = {};
  bool _workersRunning = false;

  /// 同時下載數（2 條已經很保守，再多容易被判定爬蟲）
  static const int concurrency = 2;

  /// 相鄰兩個請求的最小間隔（遇限流會自動再拉長）
  Duration _gap = const Duration(milliseconds: 1200);

  /// 下一個可發送請求的時間（全域排隊）
  DateTime _nextSlot = DateTime.now();

  /// 限流冷卻截止時間
  DateTime? _cooldownUntil;

  /// 連續限流次數（指數退避用）
  int _blockStreak = 0;

  /// 目前是否處於冷卻
  bool get throttled {
    final cd = _cooldownUntil;
    return cd != null && cd.isAfter(DateTime.now());
  }

  /// 目前每個請求的間隔（秒），給 UI 顯示
  double get gapSeconds => _gap.inMilliseconds / 1000;

  DownloadState? stateOf(int bookId) => states[bookId];

  /// 把一本書所有未下載章節排入佇列
  Future<void> enqueueBook(Book book) async {
    final bookId = book.id;
    if (bookId == null) return;
    final chapters = await _db.getChapters(bookId);
    final missing = chapters.where((c) => !c.downloaded).toList();
    final st = states[bookId];
    if (st == null || !st.running) {
      states[bookId] = DownloadState(total: chapters.length)
        ..done = chapters.length - missing.length;
    }
    _push(book, missing);
  }

  /// 只下載使用者勾選的章節
  Future<void> enqueueChapters(Book book, List<ChapterRef> picked) async {
    final bookId = book.id;
    if (bookId == null || picked.isEmpty) return;
    final keys = picked.map((c) => c.key).toSet();
    final chapters = await _db.getChapters(bookId);
    final missing =
        chapters.where((c) => keys.contains(c.key) && !c.downloaded).toList();
    if (missing.isEmpty) {
      notifyListeners();
      return;
    }
    final st = states[bookId];
    if (st == null) {
      states[bookId] = DownloadState(total: missing.length);
    } else {
      st.total += missing.length;
    }
    _push(book, missing);
  }

  void _push(Book book, List<ChapterRef> chapters) {
    final bookId = book.id!;
    if (chapters.isEmpty) {
      notifyListeners();
      return;
    }
    _paused.remove(bookId);
    _cancelled.remove(bookId);
    for (final c in chapters) {
      _queue.add(_Task(book, c));
    }
    final st = states[bookId];
    if (st != null) {
      st.paused = false;
      st.cfBlocked = false;
      if (st.error != null) st.error = null;
    }
    _startWorkers();
    notifyListeners();
  }

  void pause(int bookId) {
    _paused.add(bookId);
    states[bookId]?.paused = true;
    states[bookId]?.running = false;
    notifyListeners();
  }

  void resume(int bookId) {
    _paused.remove(bookId);
    final st = states[bookId];
    st?.paused = false;
    st?.cfBlocked = false;
    st?.error = null;
    // 手動續傳：清掉冷卻、重置退避，讓使用者能立刻重試
    _cooldownUntil = null;
    _blockStreak = 0;
    _startWorkers();
    notifyListeners();
  }

  /// 取消：清掉這本書的待處理任務（已下載的保留）
  void cancel(int bookId) {
    _cancelled.add(bookId);
    _queue.removeWhere((t) => t.book.id == bookId);
    states[bookId]?.running = false;
    states[bookId]?.paused = false;
    notifyListeners();
  }

  /// 清掉已完成/取消的狀態顯示
  void clearState(int bookId) {
    states.remove(bookId);
    notifyListeners();
  }

  void _startWorkers() {
    if (_workersRunning) return;
    _workersRunning = true;
    for (var i = 0; i < concurrency; i++) {
      _worker();
    }
  }

  _Task? _takeTask() {
    for (var i = 0; i < _queue.length; i++) {
      final t = _queue[i];
      final id = t.book.id!;
      if (_paused.contains(id) || _cancelled.contains(id)) continue;
      _queue.removeAt(i);
      return t;
    }
    return null;
  }

  Future<void> _worker() async {
    while (true) {
      final task = _takeTask();
      if (task == null) break;
      final bookId = task.book.id!;
      if (_cancelled.contains(bookId)) continue;
      final state = states[bookId];
      state?.running = true;
      await _runTask(task);
    }
    if (_queue.isEmpty) {
      _workersRunning = false;
      // 所有書的下載結束
      states.forEach((_, st) {
        if (!st.paused && !st.cfBlocked) st.running = false;
      });
      notifyListeners();
    }
  }

  /// 全域節流：確保兩個請求之間至少隔 [_gap] + 隨機抖動
  /// twkan 有 Cloudflare，間隔再乘 1.6（避免被當爬蟲）
  Future<void> _pace(String sourceId) async {
    // 冷卻中 → 等冷卻結束
    final cd = _cooldownUntil;
    if (cd != null) {
      final wait = cd.difference(DateTime.now());
      _cooldownUntil = null;
      if (wait > Duration.zero) await Future<void>.delayed(wait);
    }

    // 隨機抖動 0.3～1.0 秒（固定節奏容易被辨識）
    final jitter = 300 + Random().nextInt(700);
    final factor = sourceId == 'twkan' ? 1.6 : 1.0;
    final gap = Duration(milliseconds: (_gap.inMilliseconds * factor).round()) +
        Duration(milliseconds: jitter);

    final now = DateTime.now();
    if (_nextSlot.isBefore(now)) _nextSlot = now;
    final slot = _nextSlot;
    _nextSlot = slot.add(gap);
    final wait = slot.difference(now);
    if (wait > Duration.zero) await Future<void>.delayed(wait);
  }

  /// 「僅 Wi-Fi 下載」網路檢查：未開啟此設定、或目前是 Wi-Fi／乙太網路 → 允許
  Future<bool> _allowedByNetwork() async {
    if (!(_settings?.wifiOnlyDownload ?? false)) return true;
    try {
      final results = await Connectivity().checkConnectivity();
      return results.contains(ConnectivityResult.wifi) ||
          results.contains(ConnectivityResult.ethernet);
    } catch (_) {
      // 判斷不了網路狀態時，寧可繼續下載（不要卡死佇列）
      return true;
    }
  }

  /// 判斷錯誤是否為「被限流／被封鎖」
  static bool _looksBlocked(Object e) {
    final s = e.toString().toLowerCase();
    return s.contains('403') ||
        s.contains('429') ||
        s.contains('rate limit') ||
        s.contains('too many') ||
        s.contains('blocked') ||
        s.contains('forbidden') ||
        s.contains('access denied') ||
        s.contains('cloudflare');
  }

  /// 進入全域冷卻 + 自動降速
  void _enterCooldown(DownloadState state) {
    _blockStreak = min(_blockStreak + 1, 6);
    final seconds = min(600, 20 * (1 << (_blockStreak - 1))); // 20→40→80→…
    _cooldownUntil = DateTime.now().add(Duration(seconds: seconds));
    // 再放慢一倍（上限 6 秒／章）
    _gap = Duration(milliseconds: min(6000, _gap.inMilliseconds * 2));
    state.error = '被網站限流：已自動降速到每 ${(_gap.inMilliseconds / 1000).toStringAsFixed(1)} 秒 1 章，'
        '$seconds 秒後自動續傳（可手動按續傳立刻重試）';
    notifyListeners();
  }

  Future<void> _runTask(_Task task) async {
    final book = task.book;
    final bookId = book.id!;
    final state = states[bookId];
    if (state == null) return;
    final source = _sources.byId(book.sourceId);

    for (var attempt = 0; attempt < 4; attempt++) {
      if (_paused.contains(bookId) || _cancelled.contains(bookId)) return;

      // 僅 Wi-Fi 下載：目前走行動數據 → 暫停這本書，等回到 Wi-Fi／使用者手動續傳
      if (attempt == 0 && !await _allowedByNetwork()) {
        state.running = false;
        state.paused = true;
        state.error = S.wifiPaused;
        _paused.add(bookId);
        notifyListeners();
        return;
      }

      await _pace(book.sourceId);
      if (_paused.contains(bookId) || _cancelled.contains(bookId)) return;

      try {
        final content =
            await source.chapterContent(book.bookKey, task.chapter.key);
        await _db.saveChapterContent(
            bookId, task.chapter.key, content.paragraphs);
        task.chapter.downloaded = true;
        state.done++;
        if (state.error != null && !throttled) state.error = null;
        _blockStreak = 0; // 成功一次就重置退避
        notifyListeners();
        return;
      } on CfChallengeException {
        // 需要 Cloudflare 驗證：暫停整本書，等 UI 處理後 resume
        state.running = false;
        state.paused = true;
        state.cfBlocked = true;
        state.error = '需要 Cloudflare 驗證';
        _paused.add(bookId);
        notifyListeners();
        return;
      } catch (e) {
        if (_looksBlocked(e)) {
          _enterCooldown(state);
          continue; // 冷卻結束後重試同一章
        }
        if (attempt < 3) {
          await Future<void>.delayed(Duration(seconds: 2 + attempt * 2));
        } else {
          state.failed++;
          state.error = '下載失敗：$e';
          notifyListeners();
          return;
        }
      }
    }
  }
}
