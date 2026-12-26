/// 資料模型：書籍、章節、搜尋結果、下載狀態
library;

import 'dart:convert';

/// 一本書（書架上的單位）
class Book {
  final String sourceId; // 書源 id：twkan / xsw
  final String bookKey; // 書源內部書籍 id
  int? id; // 資料庫 row id（未入庫時為 null）

  String title;
  String? author;
  String? category;
  String? status; // 連載中 / 完本 ...
  String? intro;
  String? coverUrl;

  /// 資料夾（書單）名稱；null / 空 = 未分類
  String? folder;

  /// 標籤（可多個）
  List<String> tags;

  int totalChapters; // 目錄快取的章節數
  int lastChapterIndex; // 上次閱讀章節（-1 = 沒讀過）
  double lastOffset; // 章節內閱讀位置（0.0 ~ 1.0 捲動比例）

  /// 上次閱讀的段落索引（-1 = 沒記錄）與段內偏移（0.0 ~ 1.0）。
  /// 段落定位不怕字級／主題／螢幕寬度改變造成捲動比例漂移；
  /// 舊資料沒有這兩個值（-1 / 0）時退回 lastOffset。
  int lastPara;
  double lastParaFrac;

  int? lastReadAt; // 上次閱讀時間（ms）
  int pendingNew; // 尚未開啟看過的新章節數（徽章）

  int? addedAt; // ms since epoch
  int? updatedAt; // 目錄最後檢查更新時間

  Book({
    required this.sourceId,
    required this.bookKey,
    required this.title,
    this.id,
    this.author,
    this.category,
    this.status,
    this.intro,
    this.coverUrl,
    this.folder,
    this.tags = const [],
    this.totalChapters = 0,
    this.lastChapterIndex = -1,
    this.lastOffset = 0,
    this.lastPara = -1,
    this.lastParaFrac = 0,
    this.lastReadAt,
    this.pendingNew = 0,
    this.addedAt,
    this.updatedAt,
  });

  Map<String, Object?> toRow() => {
        'source_id': sourceId,
        'book_key': bookKey,
        'title': title,
        'author': author,
        'category': category,
        'status': status,
        'intro': intro,
        'cover_url': coverUrl,
        'folder': (folder == null || folder!.trim().isEmpty) ? null : folder!.trim(),
        'tags': tags.isEmpty ? null : jsonEncode(tags),
        'total_chapters': totalChapters,
        'last_chapter_index': lastChapterIndex,
        'last_offset': lastOffset,
        'last_para': lastPara,
        'last_para_frac': lastParaFrac,
        'last_read_at': lastReadAt,
        'pending_new': pendingNew,
        'added_at': addedAt,
        'updated_at': updatedAt,
      };

  static List<String> _tags(Object? raw) {
    if (raw is! String || raw.isEmpty) return const [];
    try {
      final v = jsonDecode(raw);
      if (v is List) return v.map((e) => '$e').where((e) => e.isNotEmpty).toList();
    } catch (_) {
      // 舊資料或損壞值 → 當作沒有標籤
    }
    return const [];
  }

  static Book fromRow(Map<String, Object?> r) => Book(
        id: r['id'] as int?,
        sourceId: r['source_id'] as String,
        bookKey: r['book_key'] as String,
        title: (r['title'] as String?) ?? '(未命名)',
        author: r['author'] as String?,
        category: r['category'] as String?,
        status: r['status'] as String?,
        intro: r['intro'] as String?,
        coverUrl: r['cover_url'] as String?,
        folder: r['folder'] as String?,
        tags: _tags(r['tags']),
        totalChapters: (r['total_chapters'] as int?) ?? 0,
        lastChapterIndex: (r['last_chapter_index'] as int?) ?? -1,
        lastOffset: (r['last_offset'] as num?)?.toDouble() ?? 0,
        lastPara: (r['last_para'] as int?) ?? -1,
        lastParaFrac: (r['last_para_frac'] as num?)?.toDouble() ?? 0,
        lastReadAt: r['last_read_at'] as int?,
        pendingNew: (r['pending_new'] as int?) ?? 0,
        addedAt: r['added_at'] as int?,
        updatedAt: r['updated_at'] as int?,
      );

  Book copyWith({int? id, int? totalChapters, int? lastChapterIndex, double? lastOffset, int? lastPara, double? lastParaFrac, int? updatedAt, int? lastReadAt, int? pendingNew, String? folder, List<String>? tags}) =>
      Book(
        sourceId: sourceId,
        bookKey: bookKey,
        id: id ?? this.id,
        title: title,
        author: author,
        category: category,
        status: status,
        intro: intro,
        coverUrl: coverUrl,
        folder: folder ?? this.folder,
        tags: tags ?? this.tags,
        totalChapters: totalChapters ?? this.totalChapters,
        lastChapterIndex: lastChapterIndex ?? this.lastChapterIndex,
        lastOffset: lastOffset ?? this.lastOffset,
        lastPara: lastPara ?? this.lastPara,
        lastParaFrac: lastParaFrac ?? this.lastParaFrac,
        lastReadAt: lastReadAt ?? this.lastReadAt,
        pendingNew: pendingNew ?? this.pendingNew,
        addedAt: addedAt,
        updatedAt: updatedAt ?? this.updatedAt,
      );
}

/// 一個書籤：某本書、某章、某一段（段落索引 0 起算）
class Bookmark {
  int? id;
  final int bookId;
  final int chapterIndex;
  String chapterTitle;
  final int paraIndex;
  String preview;
  final int createdAt;

  Bookmark({
    this.id,
    required this.bookId,
    required this.chapterIndex,
    this.chapterTitle = '',
    required this.paraIndex,
    this.preview = '',
    int? createdAt,
  }) : createdAt = createdAt ?? DateTime.now().millisecondsSinceEpoch;

  Map<String, Object?> toRow() => {
        'id': id,
        'book_id': bookId,
        'chapter_index': chapterIndex,
        'chapter_title': chapterTitle,
        'para_index': paraIndex,
        'preview': preview,
        'created_at': createdAt,
      };

  static Bookmark fromRow(Map<String, Object?> r) => Bookmark(
        id: r['id'] as int?,
        bookId: (r['book_id'] as num).toInt(),
        chapterIndex: (r['chapter_index'] as num?)?.toInt() ?? 0,
        chapterTitle: (r['chapter_title'] as String?) ?? '',
        paraIndex: (r['para_index'] as num?)?.toInt() ?? 0,
        preview: (r['preview'] as String?) ?? '',
        createdAt: (r['created_at'] as num?)?.toInt() ?? 0,
      );

  /// 段落前幾字當書籤預覽（多餘空白壓成一個空格）
  static String previewOf(String text, {int max = 60}) {
    final s = text.replaceAll(RegExp(r'\s+'), ' ').trim();
    if (s.length <= max) return s;
    return '${s.substring(0, max)}…';
  }
}

/// 全部書籤列表用：書籤＋它所屬的書（給總覽頁顯示書名）
class BookmarkWithBook {
  final Bookmark bookmark;
  final Book book;
  const BookmarkWithBook({required this.bookmark, required this.book});
}

/// 目錄中的一個章節
class ChapterRef {
  final String key; // 書源內部章節 id
  final String url; // 完整網址
  final String title;
  final int index; // 0 起算順序
  bool downloaded;

  ChapterRef({
    required this.key,
    required this.url,
    required this.title,
    required this.index,
    this.downloaded = false,
  });
}

/// 章節正文
class ChapterContent {
  final String title;
  final List<String> paragraphs;
  ChapterContent({required this.title, required this.paragraphs});
}

/// 排行榜（書源提供的書單入口）
class RankingBoard {
  final String id;
  final String name;
  final String url; // 第 1 頁網址
  final bool paged; // 是否支援翻頁
  RankingBoard({required this.id, required this.name, required this.url, this.paged = false});
}

/// 搜尋結果項目
class SearchResultItem {
  final String sourceId;
  final String bookKey;
  final String title;
  final String? author;
  final String? latestChapter;
  final String? coverUrl;
  final String? intro;
  final String? status;

  SearchResultItem({
    required this.sourceId,
    required this.bookKey,
    required this.title,
    this.author,
    this.latestChapter,
    this.coverUrl,
    this.intro,
    this.status,
  });
}

/// 單本書的下載進度
class DownloadState {
  int total;
  int done;
  int failed;
  bool running;
  bool paused;
  bool cfBlocked; // 需要 Cloudflare 驗證
  String? error;

  DownloadState({
    this.total = 0,
    this.done = 0,
    this.failed = 0,
    this.running = false,
    this.paused = false,
    this.cfBlocked = false,
    this.error,
  });

  double get progress => total <= 0 ? 0 : done / total;
}
