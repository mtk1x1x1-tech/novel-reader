import 'dart:convert';

import 'package:path/path.dart' as p;
import 'package:sqflite/sqflite.dart';

import '../models/models.dart';

/// 本機資料庫：書架、章節目錄與下載內容
class AppDatabase {
  Database? _db;

  Future<Database> get db async {
    _db ??= await _open();
    return _db!;
  }

  Future<Database> _open() async {
    final dir = await getDatabasesPath();
    return openDatabase(
      p.join(dir, 'novel_reader.db'),
      version: 5,
      onCreate: (db, version) async {
        await db.execute('''
          CREATE TABLE books(
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            source_id TEXT NOT NULL,
            book_key TEXT NOT NULL,
            title TEXT NOT NULL,
            author TEXT, category TEXT, status TEXT, intro TEXT, cover_url TEXT,
            folder TEXT, tags TEXT,
            total_chapters INTEGER DEFAULT 0,
            last_chapter_index INTEGER DEFAULT -1,
            last_offset REAL DEFAULT 0,
            last_para INTEGER DEFAULT -1,
            last_para_frac REAL DEFAULT 0,
            last_read_at INTEGER,
            pending_new INTEGER DEFAULT 0,
            added_at INTEGER, updated_at INTEGER,
            deleted_at INTEGER,
            rev TEXT,
            UNIQUE(source_id, book_key)
          )
        ''');
        await db.execute('''
          CREATE TABLE chapters(
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            book_id INTEGER NOT NULL,
            chapter_key TEXT NOT NULL,
            title TEXT, url TEXT,
            idx INTEGER NOT NULL,
            downloaded INTEGER DEFAULT 0,
            content TEXT,
            UNIQUE(book_id, chapter_key)
          )
        ''');
        await db.execute('CREATE INDEX idx_chapters_book ON chapters(book_id, idx)');
        await db.execute('''
          CREATE TABLE bookmarks(
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            book_id INTEGER NOT NULL,
            chapter_index INTEGER NOT NULL,
            chapter_title TEXT,
            para_index INTEGER NOT NULL,
            preview TEXT,
            created_at INTEGER NOT NULL,
            UNIQUE(book_id, chapter_index, para_index)
          )
        ''');
        await db.execute('CREATE INDEX idx_bookmarks_book ON bookmarks(book_id)');
      },
      onUpgrade: (db, oldVersion, newVersion) async {
        if (oldVersion < 2) {
          await db.execute('ALTER TABLE books ADD COLUMN last_read_at INTEGER');
          await db.execute(
              'ALTER TABLE books ADD COLUMN pending_new INTEGER DEFAULT 0');
        }
        if (oldVersion < 3) {
          // 雲端同步用：墓碑（刪除痕跡）與版本標記
          await db.execute('ALTER TABLE books ADD COLUMN deleted_at INTEGER');
          await db.execute('ALTER TABLE books ADD COLUMN rev TEXT');
        }
        if (oldVersion < 4) {
          // 書架分類：資料夾（書單）與標籤
          await db.execute('ALTER TABLE books ADD COLUMN folder TEXT');
          await db.execute('ALTER TABLE books ADD COLUMN tags TEXT');
        }
        if (oldVersion < 5) {
          // 段落級閱讀進度（字級／主題改變也不跑位）＋多書籤
          await db.execute(
              'ALTER TABLE books ADD COLUMN last_para INTEGER DEFAULT -1');
          await db.execute(
              'ALTER TABLE books ADD COLUMN last_para_frac REAL DEFAULT 0');
          await db.execute('''
            CREATE TABLE bookmarks(
              id INTEGER PRIMARY KEY AUTOINCREMENT,
              book_id INTEGER NOT NULL,
              chapter_index INTEGER NOT NULL,
              chapter_title TEXT,
              para_index INTEGER NOT NULL,
              preview TEXT,
              created_at INTEGER NOT NULL,
              UNIQUE(book_id, chapter_index, para_index)
            )
          ''');
          await db.execute('CREATE INDEX idx_bookmarks_book ON bookmarks(book_id)');
        }
      },
    );
  }

  /// 書架排序（下推到 SQL，避免把整批書載進記憶體後再排序）
  /// 0 最近閱讀 / 1 加入時間 / 2 書名 / 3 更新時間
  static const Map<int, String> shelfOrderBy = {
    0: 'COALESCE(last_read_at, added_at) DESC',
    1: 'added_at DESC',
    2: 'title ASC',
    3: 'updated_at DESC',
  };

  // ---------- 書籍 ----------

  Future<int> upsertBook(Book b) async {
    final database = await db;
    final rows = await database.query('books',
        where: 'source_id = ? AND book_key = ?',
        whereArgs: [b.sourceId, b.bookKey],
        limit: 1);
    final now = DateTime.now().millisecondsSinceEpoch;
    final row = {
      ...b.toRow(),
      'added_at': b.addedAt ?? now,
      'updated_at': b.updatedAt ?? now,
    };
    if (rows.isEmpty) {
      return database.insert('books', row);
    }
    final id = rows.first['id'] as int;
    // 不覆蓋閱讀進度與徽章（row 裡的值來自記憶體模型，可能過期）
    row.remove('last_chapter_index');
    row.remove('last_offset');
    row.remove('last_para');
    row.remove('last_para_frac');
    row.remove('last_read_at');
    row.remove('pending_new');
    // 書單／標籤是使用者自己整理的，重新加入（或自動收藏）時不要清掉
    row.remove('folder');
    row.remove('tags');
    row['deleted_at'] = null; // 復活墓碑（重新加入已刪除的書）
    await database.update('books', row, where: 'id = ?', whereArgs: [id]);
    return id;
  }

  /// 書架上的書（預設不含已刪除的墓碑）
  /// [sortMode] 對應 [shelfOrderBy]；未知值一律退回「加入時間」。
  Future<List<Book>> getBooks({bool includeDeleted = false, int sortMode = 1}) async {
    final database = await db;
    final rows = await database.query('books',
        where: includeDeleted ? null : 'deleted_at IS NULL',
        orderBy: shelfOrderBy[sortMode] ?? shelfOrderBy[1]);
    return rows.map(Book.fromRow).toList();
  }

  Future<Book?> getBook(int id) async {
    final database = await db;
    final rows = await database.query('books', where: 'id = ?', whereArgs: [id], limit: 1);
    return rows.isEmpty ? null : Book.fromRow(rows.first);
  }

  Future<Book?> findBook(String sourceId, String bookKey) async {
    final database = await db;
    // 只找「活著」的書：被刪除（墓碑）的書不算在書架上，
    // 這樣搜尋同一本書時才會顯示「加入書架」，重新加入會清除墓碑復活。
    final rows = await database.query('books',
        where: 'source_id = ? AND book_key = ? AND deleted_at IS NULL',
        whereArgs: [sourceId, bookKey],
        limit: 1);
    return rows.isEmpty ? null : Book.fromRow(rows.first);
  }

  /// 從書架移除：留下「墓碑」讓雲端同步可以傳播這個刪除；
  /// 已下載的章節內容直接刪掉（不再佔空間，之後需要時重新抓）。
  Future<void> deleteBook(int id, {String rev = ''}) async {
    final database = await db;
    final now = DateTime.now().millisecondsSinceEpoch;
    await database.delete('chapters', where: 'book_id = ?', whereArgs: [id]);
    await database.delete('bookmarks', where: 'book_id = ?', whereArgs: [id]);
    await database.update(
        'books',
        {'deleted_at': now, 'updated_at': now, if (rev.isNotEmpty) 'rev': rev},
        where: 'id = ?',
        whereArgs: [id]);
  }

  // ---------- 雲端同步用 ----------

  /// 全部書本（含墓碑）→ 給同步匯出用
  Future<List<Map<String, Object?>>> booksForSync() async {
    final database = await db;
    return database.query('books');
  }

  /// 章節清單（不含內文）→ 給同步匯出用
  Future<List<Map<String, Object?>>> chaptersForSync() async {
    final database = await db;
    final rows = await database.query('chapters',
        columns: ['book_id', 'chapter_key', 'title', 'url', 'idx']);
    final books = <int, Map<String, Object?>>{};
    for (final b in await database.query('books',
        columns: ['id', 'source_id', 'book_key'])) {
      books[b['id'] as int] = b;
    }
    return [
      for (final r in rows)
        if (books[r['book_id']] != null)
          {
            'source_id': books[r['book_id']]!['source_id'],
            'book_key': books[r['book_id']]!['book_key'],
            'chapter_key': r['chapter_key'],
            'title': r['title'],
            'url': r['url'],
            'idx': r['idx'],
          }
    ];
  }

  /// 套用同步合併後的書本資料（整列覆寫；不動章節內容）
  Future<void> applySyncedBooks(List<Map<String, Object?>> rows) async {
    final database = await db;
    await database.transaction((txn) async {
      for (final r in rows) {
        final existing = await txn.query('books',
            columns: ['id'],
            where: 'source_id = ? AND book_key = ?',
            whereArgs: [r['source_id'], r['book_key']],
            limit: 1);
        if (existing.isEmpty) {
          await txn.insert('books', r,
              conflictAlgorithm: ConflictAlgorithm.replace);
        } else {
          await txn.update('books', r,
              where: 'id = ?', whereArgs: [existing.first['id']]);
        }
      }
    });
  }

  /// 全部書籤（含所屬書的 source_id／book_key）→ 給同步匯出用
  Future<List<Map<String, Object?>>> bookmarksForSync() async {
    final database = await db;
    return database.rawQuery('''
      SELECT b.source_id AS source_id, b.book_key AS book_key,
             bm.chapter_index AS chapter_index, bm.chapter_title AS chapter_title,
             bm.para_index AS para_index, bm.preview AS preview,
             bm.created_at AS created_at
      FROM bookmarks bm JOIN books b ON b.id = bm.book_id
      WHERE b.deleted_at IS NULL
    ''');
  }

  /// 套用同步來的書籤：只補本機沒有的（同書同章同段不重複），不刪本機的
  Future<void> applySyncedBookmarks(List<Map<String, Object?>> rows) async {
    if (rows.isEmpty) return;
    final database = await db;
    await database.transaction((txn) async {
      final cache = <String, int?>{};
      for (final r in rows) {
        final sid = r['source_id'];
        final bk = r['book_key'];
        final cacheKey = '$sid\u0001$bk';
        var bookId = cache[cacheKey];
        if (bookId == null && !cache.containsKey(cacheKey)) {
          final found = await txn.query('books',
              columns: ['id'],
              where: 'source_id = ? AND book_key = ? AND deleted_at IS NULL',
              whereArgs: [sid, bk],
              limit: 1);
          bookId = found.isEmpty ? null : found.first['id'] as int;
          cache[cacheKey] = bookId;
        }
        if (bookId == null) continue;
        await txn.insert(
            'bookmarks',
            {
              'book_id': bookId,
              'chapter_index': (r['chapter_index'] as num?)?.toInt() ?? 0,
              'chapter_title': r['chapter_title'],
              'para_index': (r['para_index'] as num?)?.toInt() ?? 0,
              'preview': r['preview'],
              'created_at': (r['created_at'] as num?)?.toInt() ??
                  DateTime.now().millisecondsSinceEpoch,
            },
            conflictAlgorithm: ConflictAlgorithm.ignore);
      }
    });
  }

  /// 補上遠端有、本機沒有的章節（不含內文；已有的話保留本機下載內容）
  /// 忽略已刪除（有墓碑）的書，避免同步復活被刪除書籍的章節
  Future<void> applySyncedChapters(List<Map<String, Object?>> rows) async {
    final database = await db;
    await database.transaction((txn) async {
      final cache = <String, int?>{};
      for (final r in rows) {
        final sid = r['source_id'];
        final bk = r['book_key'];
        final cacheKey = '$sid\u0001$bk';
        var bookId = cache[cacheKey];
        if (bookId == null && !cache.containsKey(cacheKey)) {
          final found = await txn.query('books',
              columns: ['id'],
              where: 'source_id = ? AND book_key = ? AND deleted_at IS NULL',
              whereArgs: [sid, bk],
              limit: 1);
          bookId = found.isEmpty ? null : found.first['id'] as int;
          cache[cacheKey] = bookId;
        }
        if (bookId == null) continue;
        await txn.insert(
            'chapters',
            {
              'book_id': bookId,
              'chapter_key': r['chapter_key'],
              'title': r['title'],
              'url': r['url'],
              'idx': r['idx'],
              'downloaded': 0,
            },
            conflictAlgorithm: ConflictAlgorithm.ignore);
      }
    });
  }

  /// 某個書源目前有幾本書（刪除書源前提示用）
  Future<int> countBooksBySource(String sourceId) async {
    final database = await db;
    final rows = await database.rawQuery(
        'SELECT COUNT(*) AS n FROM books WHERE source_id = ?', [sourceId]);
    return (rows.first['n'] as int?) ?? 0;
  }

  /// 刪除某個書源的所有書與章節（寫入墓碑而非硬刪，讓同步能正確傳播刪除）。
  Future<int> deleteBooksBySource(String sourceId) async {
    final database = await db;
    final rows = await database.query('books',
        columns: ['id'], where: 'source_id = ?', whereArgs: [sourceId]);
    if (rows.isEmpty) return 0;
    final now = DateTime.now().millisecondsSinceEpoch;
    await database.transaction((txn) async {
      for (final r in rows) {
        final id = r['id'] as int;
        // 只刪除章節內容與書籤，書本寫入墓碑
        await txn.delete('chapters', where: 'book_id = ?', whereArgs: [id]);
        await txn.delete('bookmarks', where: 'book_id = ?', whereArgs: [id]);
        await txn.update('books',
            {'deleted_at': now, 'updated_at': now, 'rev': ''},
            where: 'id = ?', whereArgs: [id]);
      }
    });
    return rows.length;
  }

  Future<void> updateBookFields(int id, Map<String, Object?> fields) async {
    final database = await db;
    await database.update('books', fields, where: 'id = ?', whereArgs: [id]);
  }

  /// 設定書籍的資料夾（null / 空 = 未分類）
  Future<void> setBookFolder(int id, String? folder) async {
    final v = (folder == null || folder.trim().isEmpty) ? null : folder.trim();
    await updateBookFields(id, {
      'folder': v,
      'updated_at': DateTime.now().millisecondsSinceEpoch,
    });
  }

  /// 設定書籍的標籤
  Future<void> setBookTags(int id, List<String> tags) async {
    final clean = tags.map((t) => t.trim()).where((t) => t.isNotEmpty).toSet().toList();
    await updateBookFields(id, {
      'tags': clean.isEmpty ? null : jsonEncode(clean),
      'updated_at': DateTime.now().millisecondsSinceEpoch,
    });
  }

  /// 目前書架上用過的資料夾名稱（去重、已排序）
  Future<List<String>> folders() async {
    final database = await db;
    final rows = await database.rawQuery(
        "SELECT DISTINCT folder FROM books "
        "WHERE deleted_at IS NULL AND folder IS NOT NULL AND folder <> '' "
        "ORDER BY folder ASC");
    return rows.map((r) => '${r['folder']}').toList();
  }

  /// 把一本書改綁到另一個書源／書本（原書源失效時用）。
  /// 會清除舊章節（新書源要重新抓目錄）。目標位置已被其他書佔用時回傳 false。
  Future<bool> relinkBook(int id, String newSourceId, String newBookKey) async {
    final database = await db;
    final clash = await database.query('books',
        columns: ['id'],
        where: 'source_id = ? AND book_key = ? AND id <> ?',
        whereArgs: [newSourceId, newBookKey, id],
        limit: 1);
    if (clash.isNotEmpty) return false;
    final now = DateTime.now().millisecondsSinceEpoch;
    await database.transaction((txn) async {
      await txn.delete('chapters', where: 'book_id = ?', whereArgs: [id]);
      // 換源後章節順序不同，舊書籤的章節索引全部失效 → 清掉
      await txn.delete('bookmarks', where: 'book_id = ?', whereArgs: [id]);
      await txn.update(
          'books',
          {
            'source_id': newSourceId,
            'book_key': newBookKey,
            'total_chapters': 0,
            'last_chapter_index': -1,
            'last_offset': 0.0,
            'last_para': -1,
            'last_para_frac': 0.0,
            'pending_new': 0,
            'deleted_at': null,
            'updated_at': now,
          },
          where: 'id = ?',
          whereArgs: [id]);
    });
    return true;
  }

  /// 更新閱讀進度。[para]／[paraFrac] 是段落索引與段內偏移（-1／0 = 未記錄，退回捲動比例 [offset]）
  Future<void> setReadingPosition(int id, int chapterIndex, double offset,
      {int para = -1, double paraFrac = 0}) async {
    await updateBookFields(id, {
      'last_chapter_index': chapterIndex,
      'last_offset': offset,
      'last_para': para,
      'last_para_frac': paraFrac,
      'last_read_at': DateTime.now().millisecondsSinceEpoch,
    });
  }

  // ---------- 書籤 ----------

  /// 新增書籤（同書同章同段已存在就沿用舊的，不重複建立），回傳 id
  Future<int> addBookmark(Bookmark b) async {
    final database = await db;
    final existing = await database.query('bookmarks',
        columns: ['id'],
        where: 'book_id = ? AND chapter_index = ? AND para_index = ?',
        whereArgs: [b.bookId, b.chapterIndex, b.paraIndex],
        limit: 1);
    if (existing.isNotEmpty) return existing.first['id'] as int;
    final row = b.toRow()..remove('id');
    return database.insert('bookmarks', row);
  }

  Future<void> removeBookmark(int id) async {
    final database = await db;
    await database.delete('bookmarks', where: 'id = ?', whereArgs: [id]);
  }

  /// 一本書的所有書籤（章節順序、段內順序）
  Future<List<Bookmark>> bookmarksOf(int bookId) async {
    final database = await db;
    final rows = await database.query('bookmarks',
        where: 'book_id = ?',
        whereArgs: [bookId],
        orderBy: 'chapter_index ASC, para_index ASC');
    return rows.map(Bookmark.fromRow).toList();
  }

  /// 全部書籤＋所屬書籍（總覽頁用；已刪除的書不算）
  Future<List<BookmarkWithBook>> allBookmarks() async {
    final database = await db;
    final rows = await database.query('bookmarks', orderBy: 'created_at DESC, id DESC');
    if (rows.isEmpty) return const [];
    final books = await database.query('books', where: 'deleted_at IS NULL');
    final byId = <int, Book>{};
    for (final r in books) {
      final b = Book.fromRow(r);
      if (b.id != null) byId[b.id!] = b;
    }
    final out = <BookmarkWithBook>[];
    for (final r in rows) {
      final bm = Bookmark.fromRow(r);
      final b = byId[bm.bookId];
      if (b == null) continue;
      out.add(BookmarkWithBook(bookmark: bm, book: b));
    }
    return out;
  }

  /// 有新章節（背景檢查/書架掃描時累加，徽章用）
  Future<void> addPendingNew(int id, int n) async {
    final database = await db;
    await database.rawUpdate(
        'UPDATE books SET pending_new = pending_new + ? WHERE id = ?', [n, id]);
  }

  // ---------- 章節 ----------

  /// 合併目錄（只新增缺少的章節，不動已下載內容），回傳新增數量
  Future<int> mergeToc(int bookId, List<ChapterRef> chapters) async {
    final database = await db;
    final existing = <String>{};
    final rows = await database.query('chapters',
        columns: ['chapter_key'], where: 'book_id = ?', whereArgs: [bookId]);
    for (final r in rows) {
      existing.add(r['chapter_key'] as String);
    }
    final batch = database.batch();
    var added = 0;
    for (final c in chapters) {
      if (existing.contains(c.key)) continue;
      batch.insert('chapters', {
        'book_id': bookId,
        'chapter_key': c.key,
        'title': c.title,
        'url': c.url,
        'idx': c.index,
        'downloaded': 0,
        'content': null,
      }, conflictAlgorithm: ConflictAlgorithm.ignore);
      added++;
    }
    await batch.commit(noResult: true);
    return added;
  }

  Future<List<ChapterRef>> getChapters(int bookId) async {
    final database = await db;
    final rows = await database.query('chapters',
        where: 'book_id = ?',
        whereArgs: [bookId],
        orderBy: 'idx ASC',
        columns: ['id', 'chapter_key', 'title', 'url', 'idx', 'downloaded']);
    return rows
        .map((r) => ChapterRef(
              key: r['chapter_key'] as String,
              url: (r['url'] as String?) ?? '',
              title: (r['title'] as String?) ?? '',
              index: (r['idx'] as int?) ?? 0,
              downloaded: (r['downloaded'] as int? ?? 0) == 1,
            ))
        .toList();
  }

  Future<int> downloadedCount(int bookId) async {
    final database = await db;
    final r = await database.rawQuery(
        'SELECT COUNT(*) AS n FROM chapters WHERE book_id = ? AND downloaded = 1', [bookId]);
    return (r.first['n'] as int?) ?? 0;
  }

  /// 離線容量統計：已下載章節的總 bytes 與章節數
  Future<OfflineUsage> offlineUsage() async {
    final database = await db;
    final rows = await database.rawQuery(
        'SELECT COUNT(*) AS chapters, '
        'COALESCE(SUM(LENGTH(content)), 0) AS bytes '
        'FROM chapters WHERE downloaded = 1 AND content IS NOT NULL');
    final row = rows.isEmpty ? null : rows.first;
    final chapters = (row?['chapters'] as int?) ?? 0;
    final bytes = (row?['bytes'] as int?) ?? 0;
    final booksRows = await database.rawQuery(
        'SELECT COUNT(DISTINCT book_id) AS n FROM chapters '
        'WHERE downloaded = 1 AND content IS NOT NULL');
    final books = (booksRows.isEmpty ? 0 : (booksRows.first['n'] as int? ?? 0));
    return OfflineUsage(bytes: bytes, chapters: chapters, books: books);
  }

  /// 某本書已下載章節的總 bytes（0 = 沒有下載內容）
  Future<int> downloadedBytes(int bookId) async {
    final database = await db;
    final rows = await database.rawQuery(
        'SELECT COALESCE(SUM(LENGTH(content)), 0) AS bytes '
        'FROM chapters WHERE book_id = ? AND downloaded = 1 AND content IS NOT NULL',
        [bookId]);
    return rows.isEmpty ? 0 : (rows.first['bytes'] as int? ?? 0);
  }

  /// 清除一本書的已下載章節內容（保留目錄與閱讀進度／書籤），回傳清除的章節數
  Future<int> clearDownloadedChapters(int bookId) async {
    final database = await db;
    final n = await database.rawUpdate(
        'UPDATE chapters SET downloaded = 0, content = NULL '
        'WHERE book_id = ? AND downloaded = 1',
        [bookId]);
    return n;
  }

  /// 清除所有已下載章節內容（保留目錄與閱讀進度／書籤），回傳清除的章節數
  Future<int> clearAllDownloadedChapters() async {
    final database = await db;
    return database.rawUpdate(
        'UPDATE chapters SET downloaded = 0, content = NULL WHERE downloaded = 1');
  }

  Future<void> saveChapterContent(
      int bookId, String chapterKey, List<String> paragraphs) async {
    final database = await db;
    await database.update(
      'chapters',
      {'downloaded': 1, 'content': jsonEncode(paragraphs)},
      where: 'book_id = ? AND chapter_key = ?',
      whereArgs: [bookId, chapterKey],
    );
  }

  /// 回傳 null 代表尚未下載
  Future<List<String>?> getChapterContent(int bookId, String chapterKey) async {
    final database = await db;
    final rows = await database.query('chapters',
        columns: ['content'],
        where: 'book_id = ? AND chapter_key = ?',
        whereArgs: [bookId, chapterKey],
        limit: 1);
    if (rows.isEmpty) return null;
    final raw = rows.first['content'] as String?;
    if (raw == null) return null;
    try {
      return (jsonDecode(raw) as List).cast<String>();
    } catch (_) {
      return null;
    }
  }
}

/// 離線容量統計：已下載章節內容的總 bytes 與章節數
class OfflineUsage {
  final int bytes;
  final int chapters;
  final int books;
  const OfflineUsage({required this.bytes, required this.chapters, required this.books});

  /// 人類可讀的容量文字（KB / MB）
  String get human {
    if (bytes < 1024) return '$bytes B';
    if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(1)} KB';
    return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
  }
}
