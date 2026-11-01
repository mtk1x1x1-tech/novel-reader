import 'package:html/dom.dart';

import '../models/custom_rule.dart';
import '../models/models.dart';
import '../services/http_service.dart';
import 'clean.dart';
import 'custom_parse.dart';
import 'novel_source.dart';

/// 使用者自訂書源（進階功能）：用規則裡的 CSS 選擇器解析網站。
///
/// - 書籍 key 與章節 key 都是「完整網址」
/// - 抓頁面一律走 [fetchAny]（內建瀏覽器優先：可處理 Big5/GBK、JS 目錄與 Cloudflare）
/// - 目錄網址支援 `{key}` 樣板：讓同一網站的其他書也能找到自己的目錄頁
class CustomSource implements NovelSource {
  final CustomRule rule;
  final HttpService _http;
  CustomSource(this.rule, this._http);

  @override
  String get id => 'custom:${rule.id}';

  @override
  String get name => rule.name;

  @override
  String get userAgent => HttpService.desktopUa;

  @override
  String get baseUrl => 'https://${rule.host}';

  @override
  List<RankingBoard> get boards => const [];

  /// 自訂書源不支援站內搜尋（沒有規則可以描述搜尋結果頁）
  @override
  Future<List<SearchResultItem>> search(String keyword) async => const [];

  @override
  Future<List<SearchResultItem>> loadBoard(RankingBoard board,
          {int page = 1}) async =>
      const [];

  /// 這個網域是否被允許（書源網域、其子網域，或使用者明確允許的額外網域）
  bool allowsHost(Uri uri) {
    if (hostMatches(uri, rule.host)) return true;
    for (final h in rule.extraHosts) {
      if (hostMatches(uri, h)) return true;
    }
    return false;
  }

  @override
  String? matchBookKey(Uri uri) {
    if (uri.scheme != 'http' && uri.scheme != 'https') return null;
    if (!allowsHost(uri)) return null;
    return uri.replace(fragment: '').toString();
  }

  /// 章節網址一律先開書（目錄），不猜章節 key
  @override
  String? matchChapterKey(Uri uri) => null;

  Future<String> _fetch(String url) => fetchAny(url, _http);

  /// 從網址取出書 key（精靈會產生 idRegex）
  String? bookKeyOf(String url) {
    final re = rule.idRegex.trim();
    if (re.isEmpty) return null;
    try {
      final uri = Uri.tryParse(url);
      final target = (uri != null && uri.path.isNotEmpty) ? uri.path : url;
      return RegExp(re).firstMatch(target)?.group(1);
    } catch (_) {
      return null;
    }
  }

  /// 這本書的目錄網址（沒有樣板就用書本網址本身）
  String tocUrlFor(String bookKey) {
    final t = rule.tocTemplate.trim();
    if (t.isEmpty || !t.contains('{key}')) return bookKey;
    final key = bookKeyOf(bookKey);
    if (key == null) return bookKey;
    return t.replaceAll('{key}', Uri.encodeComponent(key));
  }

  @override
  Future<Book> bookDetail(String bookKey) async {
    // 書本頁優先（有 og/標題），失敗才用目錄頁
    Document doc;
    try {
      doc = parseHtml(await _fetch(bookKey));
    } catch (_) {
      doc = parseHtml(await _fetch(tocUrlFor(bookKey)));
    }
    final cover = guessCover(doc, bookKey);
    final coverUri = cover == null ? null : Uri.tryParse(cover);
    return Book(
      sourceId: id,
      bookKey: bookKey,
      title: guessTitle(doc),
      author: guessAuthor(doc),
      intro: guessIntro(doc),
      coverUrl: (coverUri != null && allowsHost(coverUri)) ? cover : null,
    );
  }

  /// 抓目錄：先用（樣板指定的）目錄頁；不足 3 章就換書本頁、
  /// 再不行就跟隨頁面上的「目錄」連結。
  Future<List<ChapterLink>> collectToc(String bookKey) async {
    final out = <ChapterLink>[];
    final seen = <String>{};
    final tried = <String>{};

    Future<int> crawl(String start) async {
      var pageUrl = start;
      var pages = 0;
      var addedBefore = out.length;
      while (pageUrl.isNotEmpty && tried.add(pageUrl) && pages++ < 30) {
        String html;
        try {
          html = await _fetch(pageUrl);
        } catch (e) {
          // 單頁失敗：記錄錯誤但繼續嘗試下一個後備方案
          break;
        }
        final doc = parseHtml(html);
        for (final l
            in collectChapterLinks(doc, rule.linkSel, pageUrl, allowHost: allowsHost)) {
          if (seen.add(l.url)) out.add(l);
        }
        // 有分頁選擇器才續抓；否則抓完這頁就結束
        final nextSel = rule.nextSel.trim();
        if (nextSel.isEmpty) break;
        Element? next;
        try {
          next = doc.querySelector(nextSel);
        } catch (_) {
          next = null;
        }
        final href = (next?.attributes['href'] ?? '').trim();
        final abs = href.isEmpty ? null : absoluteUrl(pageUrl, href);
        if (abs == null || tried.contains(abs)) break;
        pageUrl = abs;
      }
      return out.length - addedBefore;
    }

    final start = tocUrlFor(bookKey);
    try {
      await crawl(start);
    } catch (_) {}
    if (out.length < 3 && start != bookKey) {
      try {
        await crawl(bookKey);
      } catch (_) {}
    }
    if (out.length < 3) {
      // 最後手段：在書本頁找「目錄／章節列表」連結再抓一次
      try {
        final doc = parseHtml(await _fetch(bookKey));
        final toc = findTocUrl(doc, bookKey);
        if (toc != null && !tried.contains(toc)) await crawl(toc);
      } catch (_) {}
    }
    return fixChapterOrder(out);
  }

  @override
  Future<List<ChapterRef>> loadToc(String bookKey,
      {int knownChapterCount = 0}) async {
    final ordered = await collectToc(bookKey);
    var idx = 0;
    return ordered
        .map((l) => ChapterRef(
              key: l.url,
              url: l.url,
              title: l.title,
              index: idx++,
            ))
        .toList();
  }

  @override
  Future<ChapterContent> chapterContent(
      String bookKey, String chapterKey) async {
    final url = chapterKey.startsWith('http')
        ? chapterKey
        : (absoluteUrl(bookKey, chapterKey) ?? bookKey);
    // 章節網址必須落在允許的網域內，否則不代為發送請求
    final target = Uri.tryParse(url);
    if (target == null || !allowsHost(target)) {
      throw FetchException('這個章節的網址不在書源允許的網域內，已略過：$url');
    }
    final doc = parseHtml(await _fetch(url));
    final html = contentHtml(doc, rule.contentSel) ?? '';
    final paragraphs = cleanParagraphs(html);
    final title = _chapterTitle(doc, paragraphs);
    dropTitleParagraph(paragraphs, title);
    if (paragraphs.isEmpty) {
      throw FetchException(
          '抓不到內文。請到「設定 → 進階：自訂書源」編輯這本書源，確認「內文選擇器」是否正確');
    }
    return ChapterContent(title: title, paragraphs: paragraphs);
  }

  String _chapterTitle(Document doc, List<String> paragraphs) {
    final h = doc.querySelector('h1')?.text.trim();
    if (h != null && h.isNotEmpty && h.length <= 60) return h;
    final t = doc.querySelector('title')?.text.trim() ?? '';
    if (t.isNotEmpty) return t.split(RegExp(r'[_\-|｜（(]')).first.trim();
    return paragraphs.isNotEmpty ? paragraphs.first : '章節';
  }
}
