import 'dart:typed_data';

import '../models/models.dart';
import '../sources/novel_source.dart';
import '../sources/source_registry.dart';
import 'cover_cache.dart';
import 'http_service.dart';
import 'library_service.dart';

/// 一個封面候選（來自書源詳情頁或搜尋結果）
class CoverCandidate {
  final String url;
  final String sourceName;
  final String userAgent;
  final String title;
  final String? author;

  const CoverCandidate({
    required this.url,
    required this.sourceName,
    required this.userAgent,
    required this.title,
    this.author,
  });
}

/// 封面服務：手動「到其他書源找封面」＋套用／刪除。
///
/// 沒有封面的書由 `ui/widgets.dart GeneratedCover` 本地生成文字封面
/// （不連網、不會抓錯書），這裡只處理使用者主動要求的封面搜尋。
///
/// 搜尋規則：用「書名」到其他書源搜尋，只接受書名（與作者）對得上的結果；
/// 下載圖片後檢查檔頭，避免站方回 HTML 錯誤頁被當成封面。
class CoverService {
  final HttpService http;
  final SourceRegistry registry;
  final LibraryService library;

  CoverService({
    required this.http,
    required this.registry,
    required this.library,
  });

  /// 兩次網路動作之間的最小間隔（避免被站方當爬蟲）
  static const Duration pace = Duration(milliseconds: 1200);

  /// 找封面候選（封面面板的「自動搜尋」用）。
  /// [maxSources] 是除了原書源之外，最多再問幾個書源。
  Future<List<CoverCandidate>> candidates(Book book,
      {int maxSources = 4}) async {
    final out = <CoverCandidate>[];
    final seen = <String>{};

    void add(String? raw, NovelSource src, {String? title, String? author}) {
      final url = resolveCoverUrl(raw, src.baseUrl);
      if (url == null || !seen.add(url)) return;
      out.add(CoverCandidate(
        url: url,
        sourceName: src.name,
        userAgent: src.userAgent,
        title: title ?? book.title,
        author: author,
      ));
    }

    // 1) 原書源詳情頁（最準；加入書架時可能剛好沒抓到）
    try {
      final own = registry.byId(book.sourceId);
      if (own is! MissingSource) {
        final d = await own.bookDetail(book.bookKey);
        add(d.coverUrl, own, title: d.title, author: d.author);
      }
    } catch (_) {
      // 書源失效／Cloudflare／斷線 → 繼續問其他書源
    }

    // 2) 其他書源用書名搜尋
    final others = registry.all
        .where((s) => s.id != book.sourceId)
        .toList(growable: false);
    var tried = 0;
    for (final src in others) {
      if (tried >= maxSources || out.length >= maxSources * 3) break;
      tried++;
      try {
        final items = await _searchWithFallback(src, book.title);
        for (final it in items) {
          if (!titleMatches(book.title, it.title)) continue;
          if (!authorMatches(book.author, it.author)) continue;
          add(it.coverUrl, src, title: it.title, author: it.author);
        }
      } catch (_) {
        // 個別書源失敗不影響其他來源
      }
      await Future<void>.delayed(pace);
    }
    return out;
  }

  /// 下載並檢查是不是真的圖片（順便寫進磁碟快取，書架立刻有圖）。
  Future<bool> probeImage(String url, {String? userAgent}) async {
    try {
      final bytes = await http.getBytes(url, userAgent: userAgent);
      if (!looksLikeImage(bytes)) return false;
      await CoverDiskCache.write(url, bytes);
      return true;
    } catch (_) {
      return false;
    }
  }

  /// 套用封面（手動選擇的都算「使用者決定」，之後不再自動更動）
  Future<bool> applyCover(Book book, String url) async {
    final id = book.id;
    if (id == null) return false;
    final old = book.coverUrl;
    await library.setCoverUrl(id, url);
    // 換成新圖時刪掉舊的本機封面檔（避免檔案越積越多）
    if (old != null && old != url) {
      CoverDiskCache.forget(old);
      final name = CoverDiskCache.localNameOf(old);
      if (name != null) await CoverDiskCache.deleteLocal(name);
    }
    return true;
  }

  /// 刪除封面（之後書架顯示本地生成的文字封面）
  Future<void> removeCover(Book book) async {
    final id = book.id;
    if (id == null) return;
    final old = book.coverUrl;
    await library.setCoverUrl(id, null);
    if (old != null) CoverDiskCache.forget(old);
    final name = CoverDiskCache.localNameOf(old);
    if (name != null) await CoverDiskCache.deleteLocal(name);
  }

  // ---------------- 內部 ----------------

  /// 搜尋長書名常查不到（部分站只支援短關鍵字）→ 沒結果再試前 4 個字
  Future<List<SearchResultItem>> _searchWithFallback(
      NovelSource src, String title) async {
    final t = title.trim();
    if (t.isEmpty) return const [];
    var items = await src.search(t);
    if (items.isEmpty && t.length > 4) {
      items = await src.search(t.substring(0, 4));
    }
    return items;
  }

  /// 圖片檔頭檢查（站方有時回 200 但內容是 HTML 錯誤頁）
  static bool looksLikeImage(Uint8List b) {
    if (b.length < 12) return false;
    if (b[0] == 0xFF && b[1] == 0xD8 && b[2] == 0xFF) return true; // JPEG
    if (b[0] == 0x89 && b[1] == 0x50 && b[2] == 0x4E && b[3] == 0x47) {
      return true; // PNG
    }
    if (b[0] == 0x47 && b[1] == 0x49 && b[2] == 0x46) return true; // GIF
    if (b[0] == 0x52 &&
        b[1] == 0x49 &&
        b[2] == 0x46 &&
        b[3] == 0x46 &&
        b[8] == 0x57 &&
        b[9] == 0x45 &&
        b[10] == 0x42 &&
        b[11] == 0x50) {
      return true; // WEBP
    }
    if (b[0] == 0x42 && b[1] == 0x4D) return true; // BMP
    return false;
  }

  static String _norm(String s) => s
      .toLowerCase()
      .replaceAll(RegExp(r'<[^>]+>'), '')
      .replaceAll(
          RegExp(r'[\s\u00A0《》〈〉「」『』\[\]（）()【】<>·,，.。!！?？:：;；\-—_…~～"’“”]'),
          '');

  /// 書名比對：忽略空白／標點／大小寫；較長的一方包含較短的一方也算
  /// （只接受較短者 ≥ 4 字，避免 2 字書名亂配）。
  static bool titleMatches(String want, String got) {
    final a = _norm(want);
    final b = _norm(got);
    if (a.isEmpty || b.isEmpty) return false;
    if (a == b) return true;
    final shorter = a.length <= b.length ? a : b;
    final longer = a.length <= b.length ? b : a;
    return shorter.length >= 4 && longer.contains(shorter);
  }

  /// 作者比對：任一邊沒有作者就不擋；都有時要相等或互相包含。
  static bool authorMatches(String? want, String? got) {
    if (want == null || got == null) return true;
    final a = _norm(want);
    final b = _norm(got);
    if (a.isEmpty || b.isEmpty) return true;
    return a == b || a.contains(b) || b.contains(a);
  }
}
