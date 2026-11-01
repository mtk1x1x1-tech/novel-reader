/// 雲端同步的資料格式（`novel-sync/1`）——這是「加密前」的內容。
///
/// 不含：Cloudflare cookie、已下載內文。
/// 書本資料的欄位刻意與資料庫 books 表的欄位一致，方便直接套用。
class SyncBook {
  final String sourceId;
  final String bookKey;
  String title;
  String? author;
  String? category;
  String? status;
  String? intro;
  String? coverUrl;
  String? folder;
  String? tags;
  int totalChapters;
  int lastChapterIndex;
  double lastOffset;
  int? lastReadAt;
  int pendingNew;
  int? addedAt;
  int? updatedAt;
  int? deletedAt;
  String rev;

  SyncBook({
    required this.sourceId,
    required this.bookKey,
    required this.title,
    this.author,
    this.category,
    this.status,
    this.intro,
    this.coverUrl,
    this.folder,
    this.tags,
    this.totalChapters = 0,
    this.lastChapterIndex = -1,
    this.lastOffset = 0,
    this.lastReadAt,
    this.pendingNew = 0,
    this.addedAt,
    this.updatedAt,
    this.deletedAt,
    this.rev = '',
  });

  static int? _i(Object? v) => v == null ? null : (v as num).toInt();
  static double _d(Object? v) => v == null ? 0.0 : (v as num).toDouble();

  static SyncBook fromRow(Map<String, Object?> r) => SyncBook(
        sourceId: '${r['source_id']}',
        bookKey: '${r['book_key']}',
        title: '${r['title'] ?? '(未命名)'}',
        author: r['author'] as String?,
        category: r['category'] as String?,
        status: r['status'] as String?,
        intro: r['intro'] as String?,
        coverUrl: r['cover_url'] as String?,
        folder: r['folder'] as String?,
        tags: r['tags'] as String?,
        totalChapters: _i(r['total_chapters']) ?? 0,
        lastChapterIndex: _i(r['last_chapter_index']) ?? -1,
        lastOffset: _d(r['last_offset']),
        lastReadAt: _i(r['last_read_at']),
        pendingNew: _i(r['pending_new']) ?? 0,
        addedAt: _i(r['added_at']),
        updatedAt: _i(r['updated_at']),
        deletedAt: _i(r['deleted_at']),
        rev: '${r['rev'] ?? ''}',
      );

  Map<String, Object?> toRow() => {
        'source_id': sourceId,
        'book_key': bookKey,
        'title': title,
        'author': author,
        'category': category,
        'status': status,
        'intro': intro,
        'cover_url': coverUrl,
        'folder': folder,
        'tags': tags,
        'total_chapters': totalChapters,
        'last_chapter_index': lastChapterIndex,
        'last_offset': lastOffset,
        'last_read_at': lastReadAt,
        'pending_new': pendingNew,
        'added_at': addedAt,
        'updated_at': updatedAt,
        'deleted_at': deletedAt,
        'rev': rev,
      };

  Map<String, Object?> toJson() => toRow();

  bool get isDeleted => deletedAt != null;

  String get key => '$sourceId\u0001$bookKey';
  int get stamp => updatedAt ?? 0;
}

/// 章節清單（不含內文）
class SyncChapter {
  final String sourceId;
  final String bookKey;
  final String chapterKey;
  final String? title;
  final String? url;
  final int idx;

  SyncChapter({
    required this.sourceId,
    required this.bookKey,
    required this.chapterKey,
    this.title,
    this.url,
    required this.idx,
  });

  static SyncChapter fromRow(Map<String, Object?> r) => SyncChapter(
        sourceId: '${r['source_id']}',
        bookKey: '${r['book_key']}',
        chapterKey: '${r['chapter_key']}',
        title: r['title'] as String?,
        url: r['url'] as String?,
        idx: (r['idx'] as num?)?.toInt() ?? 0,
      );

  Map<String, Object?> toRow() => {
        'source_id': sourceId,
        'book_key': bookKey,
        'chapter_key': chapterKey,
        'title': title,
        'url': url,
        'idx': idx,
      };

  String get key => '$sourceId\u0001$bookKey\u0001$chapterKey';
}

/// 書源相關設定（設定檔／自訂書源／改名／隱藏）
class SyncSources {
  final List<Map<String, Object?>> defs;
  final List<Map<String, Object?>> customRules;
  final List<String> disabled;
  final Map<String, String> names;

  const SyncSources({
    this.defs = const [],
    this.customRules = const [],
    this.disabled = const [],
    this.names = const {},
  });

  Map<String, Object?> toJson() => {
        'defs': defs,
        'customRules': customRules,
        'disabled': disabled,
        'names': names,
      };

  static SyncSources fromJson(Map<String, Object?> j) => SyncSources(
        defs: (j['defs'] as List?)
                ?.whereType<Map>()
                .map((e) => Map<String, Object?>.from(e))
                .toList() ??
            const [],
        customRules: (j['customRules'] as List?)
                ?.whereType<Map>()
                .map((e) => Map<String, Object?>.from(e))
                .toList() ??
            const [],
        disabled:
            (j['disabled'] as List?)?.map((e) => '$e').toList() ?? const [],
        names: (j['names'] as Map?) == null
            ? const {}
            : Map<String, String>.fromEntries((j['names'] as Map)
                .entries
                .map((e) => MapEntry('${e.key}', '${e.value}'))),
      );
}

/// 一份同步快照
class SyncPayload {
  static const String format = 'novel-sync/1';

  String deviceId;
  String deviceName;
  int exportedAt;
  List<SyncBook> books;
  List<SyncChapter> chapters;
  SyncSources sources;

  /// 閱讀器設定（字級、主題、TTS…）
  Map<String, Object?> settings;

  /// 每本書的目錄排序（正序/倒序）
  Map<String, bool> chapterOrder;

  SyncPayload({
    required this.deviceId,
    required this.deviceName,
    required this.exportedAt,
    this.books = const [],
    this.chapters = const [],
    this.sources = const SyncSources(),
    this.settings = const {},
    this.chapterOrder = const {},
  });

  Map<String, Object?> toJson() => {
        'format': format,
        'deviceId': deviceId,
        'deviceName': deviceName,
        'exportedAt': exportedAt,
        'books': books.map((b) => b.toJson()).toList(),
        'chapters': chapters.map((c) => c.toRow()).toList(),
        'sources': sources.toJson(),
        'settings': settings,
        'chapterOrder': chapterOrder,
      };

  static SyncPayload fromJson(Map<String, Object?> j) {
    final fmt = '${j['format'] ?? ''}';
    if (fmt != format) {
      throw FormatException('同步檔格式不符（$fmt，本版支援 $format）');
    }
    return SyncPayload(
      deviceId: '${j['deviceId'] ?? ''}',
      deviceName: '${j['deviceName'] ?? ''}',
      exportedAt: (j['exportedAt'] as num?)?.toInt() ?? 0,
      books: (j['books'] as List?)
              ?.whereType<Map>()
              .map((e) => SyncBook.fromRow(Map<String, Object?>.from(e)))
              .toList() ??
          const [],
      chapters: (j['chapters'] as List?)
              ?.whereType<Map>()
              .map((e) => SyncChapter.fromRow(Map<String, Object?>.from(e)))
              .toList() ??
          const [],
      sources: j['sources'] is Map
          ? SyncSources.fromJson(Map<String, Object?>.from(j['sources'] as Map))
          : const SyncSources(),
      settings: j['settings'] is Map
          ? Map<String, Object?>.from(j['settings'] as Map)
          : const {},
      chapterOrder: (j['chapterOrder'] as Map?) == null
          ? const {}
          : Map<String, bool>.fromEntries((j['chapterOrder'] as Map)
              .entries
              .map((e) => MapEntry('${e.key}', e.value == true))),
    );
  }

  /// 合併兩份快照（回傳新的快照）。
  ///
  /// 規則（v1，保守且可預期）：
  /// - 書本：以 `updated_at` 較新者的「書名等資訊」為準；
  ///   **閱讀進度取 `last_read_at` 較新者**（誰最近在讀就聽誰的）；
  ///   刪除以墓碑 `deleted_at` 為準（比對方的最後更新新才算刪除）。
  ///   兩邊都有同一本書 → 取 `deleted_at` 較新者優先，其次比 `updated_at`。
  /// - 章節清單：以 key 取聯集（不覆蓋本機已有的下載內容）。
  /// - 書源：設定檔／自訂規則以 id 取聯集（同 id 取較新快照）；
  ///   「隱藏清單」與「改名」以較新快照為準（避免復原被舊資料蓋掉）。
  /// - 設定與目錄排序：以較新快照為準。
  static SyncPayload merge(SyncPayload a, SyncPayload b) {
    final aNewer = a.exportedAt >= b.exportedAt;
    final newer = aNewer ? a : b;
    final older = aNewer ? b : a;

    // ---- 書本 ----
    final byKey = <String, SyncBook>{};
    for (final book in older.books) {
      byKey[book.key] = book;
    }
    for (final book in newer.books) {
      final other = byKey[book.key];
      if (other == null) {
        byKey[book.key] = book;
        continue;
      }
      byKey[book.key] = _mergeBook(book, other);
    }

    // ---- 章節 ----
    final chapters = <String, SyncChapter>{};
    for (final c in [...older.chapters, ...newer.chapters]) {
      chapters.putIfAbsent(c.key, () => c);
    }

    // ---- 書源 ----
    final defs = <String, Map<String, Object?>>{};
    for (final d in [...older.sources.defs, ...newer.sources.defs]) {
      final id = '${d['id'] ?? ''}';
      if (id.isEmpty) continue;
      defs[id] = d;
    }
    final rules = <String, Map<String, Object?>>{};
    for (final r in [...older.sources.customRules, ...newer.sources.customRules]) {
      final id = '${r['id'] ?? ''}';
      if (id.isEmpty) continue;
      rules[id] = r;
    }

    // ---- 設定 ----
    final disabled = {...older.sources.disabled, ...newer.sources.disabled};
    final names = {...older.sources.names, ...newer.sources.names};
    final settings = {...older.settings, ...newer.settings};
    final chapterOrder = {...older.chapterOrder, ...newer.chapterOrder};

    return SyncPayload(
      deviceId: newer.deviceId,
      deviceName: newer.deviceName,
      exportedAt: DateTime.now().millisecondsSinceEpoch,
      books: byKey.values.toList(),
      chapters: chapters.values.toList(),
      sources: SyncSources(
        defs: defs.values.toList(),
        customRules: rules.values.toList(),
        disabled: disabled.toList(),
        names: names,
      ),
      settings: settings,
      chapterOrder: chapterOrder,
    );
  }

  static SyncBook _mergeBook(SyncBook x, SyncBook y) {
    // 刪除優先：取較新的「刪除或更新」時間判斷
    final xDel = x.deletedAt;
    final yDel = y.deletedAt;
    if (xDel != null || yDel != null) {
      final xT = xDel ?? x.stamp;
      final yT = yDel ?? y.stamp;
      if (xT >= yT && xDel != null) return x;
      if (yT > xT && yDel != null) return y;
    }
    // 資訊以 updated_at 較新者為底（建立副本避免突變）
    final base = x.stamp >= y.stamp ? x : y;
    final other = identical(base, x) ? y : x;
    final result = SyncBook(
      sourceId: base.sourceId,
      bookKey: base.bookKey,
      title: base.title,
      author: base.author,
      category: base.category,
      status: base.status,
      intro: base.intro,
      coverUrl: base.coverUrl,
      folder: base.folder ?? other.folder,
      tags: base.tags ?? other.tags,
      totalChapters: base.totalChapters,
      lastChapterIndex: base.lastChapterIndex,
      lastOffset: base.lastOffset,
      lastReadAt: base.lastReadAt,
      pendingNew: base.pendingNew,
      addedAt: base.addedAt,
      updatedAt: base.updatedAt,
      deletedAt: base.deletedAt,
      rev: base.rev,
    );
    // 閱讀進度：誰最近在讀就聽誰的
    final bx = x.lastReadAt ?? 0;
    final by = y.lastReadAt ?? 0;
    if (bx != by) {
      final reader = bx > by ? x : y;
      result.lastChapterIndex = reader.lastChapterIndex;
      result.lastOffset = reader.lastOffset;
      result.lastReadAt = reader.lastReadAt;
      result.pendingNew = reader.pendingNew;
    } else {
      result.pendingNew = x.pendingNew < y.pendingNew ? x.pendingNew : y.pendingNew;
    }
    result.addedAt ??= other.addedAt;
    if (result.totalChapters < other.totalChapters && other.deletedAt == null) {
      result.totalChapters = other.totalChapters;
    }
    return result;
  }
}
