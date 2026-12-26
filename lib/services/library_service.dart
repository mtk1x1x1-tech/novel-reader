import 'dart:async';

import 'package:flutter/foundation.dart';

import '../models/models.dart';
import '../sources/hant.dart';
import 'db.dart';
import 'settings.dart';

/// 書架服務：管理已收藏的書、閱讀進度
class LibraryService extends ChangeNotifier {
  final AppDatabase _db;
  final SettingsService? _settings;
  List<Book> books = [];

  /// 目前書架排序（0 最近閱讀 / 1 加入時間 / 2 書名 / 3 更新時間）
  int sortMode = 0;

  /// 目前書架上用過的資料夾（書單）名稱
  List<String> folders = [];

  /// 有新章節的書：bookId -> 新章數（書架紅點徽章，從 books[].pendingNew 對映）
  final Map<int, int> updateBadges = {};

  LibraryService(this._db, [this._settings]);

  /// 從 DB 書籍資料同步徽章
  void _syncBadges() {
    updateBadges.clear();
    for (final b in books) {
      if (b.pendingNew > 0) updateBadges[b.id!] = b.pendingNew;
    }
  }

  Future<void> load({int? sortMode}) async {
    if (sortMode != null) {
      this.sortMode = sortMode;
    } else {
      this.sortMode = _settings?.shelfSortIndex ?? this.sortMode;
    }
    // 排序下推到 SQL（不再把整批書載進記憶體後才排）
    books = await _db.getBooks(sortMode: this.sortMode);
    folders = await _db.folders();
    _syncBadges();
    notifyListeners();
  }

  Future<Book?> findById(int id) => _db.getBook(id);

  Future<Book?> find(String sourceId, String bookKey) => _db.findBook(sourceId, bookKey);

  /// 新增或更新書籍（含目錄），回傳入庫後的 Book
  Future<Book> saveBookWithToc(Book book, List<ChapterRef> chapters) async {
    final id = await _db.upsertBook(book);
    await _db.mergeToc(id, chapters);
    final saved = await _db.getBook(id);
    final updated = saved ?? book.copyWith(id: id);
    updated.totalChapters = chapters.length;
    await _db.updateBookFields(id, {
      'total_chapters': chapters.length,
      'updated_at': DateTime.now().millisecondsSinceEpoch,
    });
    _replaceInList(updated);
    notifyListeners();
    return updated;
  }

  /// 更新書籍詮釋資料（不加目錄，例如閱讀前自動收藏）
  Future<Book> saveBook(Book book) async {
    final id = await _db.upsertBook(book);
    final saved = await _db.getBook(id);
    final updated = saved ?? book.copyWith(id: id);
    _replaceInList(updated);
    notifyListeners();
    return updated;
  }

  /// 合併新章節（檢查更新用），回傳新增章數
  Future<int> mergeNewChapters(Book book, List<ChapterRef> chapters) async {
    final id = book.id!;
    final added = await _db.mergeToc(id, chapters);
    if (added > 0) {
      final total = await _chapterCount(id);
      await _db.updateBookFields(id, {
        'total_chapters': total,
        'updated_at': DateTime.now().millisecondsSinceEpoch,
      });
      // 徽章累加（持久化，開書後清除）
      await _db.addPendingNew(id, added);
      final fresh = await _db.getBook(id);
      if (fresh != null) {
        _replaceInList(fresh);
      }
      _syncBadges();
      notifyListeners();
    }
    return added;
  }

  /// 開書時清除「新章節」徽章
  void clearUpdateBadge(int bookId) {
    updateBadges.remove(bookId);
    final i = books.indexWhere((b) => b.id == bookId);
    if (i >= 0) books[i].pendingNew = 0;
    _db.updateBookFields(bookId, {'pending_new': 0});
    notifyListeners();
  }

  Future<int> _chapterCount(int bookId) async {
    final chapters = await _db.getChapters(bookId);
    return chapters.length;
  }

  /// 靜默更新閱讀位置（不觸發 UI 重建；返回書架時再通知）。
  /// [para]／[paraFrac] 是段落索引與段內偏移（-1／0 = 未記錄，只存捲動比例）
  Future<void> setReadingPosition(int bookId, int chapterIndex, double offset,
      {int para = -1, double paraFrac = 0}) async {
    await _db.setReadingPosition(bookId, chapterIndex, offset,
        para: para, paraFrac: paraFrac);
    final i = books.indexWhere((b) => b.id == bookId);
    if (i >= 0) {
      books[i].lastChapterIndex = chapterIndex;
      books[i].lastOffset = offset;
      books[i].lastPara = para;
      books[i].lastParaFrac = paraFrac;
    }
  }

  /// 一本書的所有書籤
  Future<List<Bookmark>> bookmarksOf(int bookId) => _db.bookmarksOf(bookId);

  /// 新增書籤，回傳 id（同段重複加入會回傳既有 id）
  Future<int> addBookmark(Bookmark bm) => _db.addBookmark(bm);

  /// 刪除書籤
  Future<void> removeBookmark(int id) => _db.removeBookmark(id);

  /// 通知書架更新閱讀進度顯示（離開閱讀器時呼叫）
  void notifyUI() => notifyListeners();

  /// 設定資料夾（書單）
  Future<void> setFolder(int bookId, String? folder) async {
    await _db.setBookFolder(bookId, folder);
    final i = books.indexWhere((b) => b.id == bookId);
    if (i >= 0) {
      books[i].folder = (folder == null || folder.trim().isEmpty) ? null : folder.trim();
    }
    folders = await _db.folders();
    notifyListeners();
  }

  /// 設定標籤
  Future<void> setTags(int bookId, List<String> tags) async {
    await _db.setBookTags(bookId, tags);
    final clean =
        tags.map((t) => t.trim()).where((t) => t.isNotEmpty).toSet().toList();
    final i = books.indexWhere((b) => b.id == bookId);
    if (i >= 0) books[i].tags = clean;
    notifyListeners();
  }

  /// 設定封面（`http(s)` 網址或 `local:<檔名>`；null / 空 = 沒有封面）。
  /// 會更新 updated_at，讓手動封面也能同步到其他裝置。
  Future<void> setCoverUrl(int bookId, String? url) async {
    final v = (url == null || url.trim().isEmpty) ? null : url.trim();
    await _db.updateBookFields(bookId, {
      'cover_url': v,
      'updated_at': DateTime.now().millisecondsSinceEpoch,
    });
    final i = books.indexWhere((b) => b.id == bookId);
    if (i >= 0) {
      books[i].coverUrl = v;
      notifyListeners();
    }
  }

  /// 重新綁定到其他書源（原書源失效時）。回傳 false 表示目標已被佔用。
  Future<bool> relink(int bookId, String newSourceId, String newBookKey) async {
    final ok = await _db.relinkBook(bookId, newSourceId, newBookKey);
    if (ok) await load();
    return ok;
  }

  Future<void> removeBook(int bookId) async {
    await _db.deleteBook(bookId);
    books.removeWhere((b) => b.id == bookId);
    notifyListeners();
  }

  Future<List<ChapterRef>> chaptersOf(Book book) async {
    final list = await _db.getChapters(book.id!);
    if (book.sourceId != 'shuba') return list;
    // 舊版書架上的目錄標題可能是簡體 → 讀取時補轉（新目錄已在書源層轉過）
    return [
      for (final c in list)
        ChapterRef(
          key: c.key,
          url: c.url,
          title: Hant.maybeToTraditional(c.title),
          index: c.index,
          downloaded: c.downloaded,
        ),
    ];
  }

  Future<int> downloadedCount(Book book) => _db.downloadedCount(book.id!);

  void _replaceInList(Book book) {
    final i = books.indexWhere((b) => b.id == book.id);
    if (i >= 0) {
      books[i] = book;
    } else {
      books.insert(0, book);
    }
  }
}
