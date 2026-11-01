import 'package:html/dom.dart';
import 'package:html/parser.dart' as html_parser;

import '../models/models.dart';
import '../models/source_def.dart';
import '../services/http_service.dart';
import 'clean.dart';
import 'custom_parse.dart';
import 'novel_source.dart';

/// 由「書源設定檔」（[SourceDef]）驅動的書源：不用改程式就能新增網站。
///
/// 抓取一律走 [fetchAny]／[fetchAnyPost]（內建瀏覽器優先），因此：
/// - 可處理 Big5／GBK 編碼
/// - 可處理 JS 產生的頁面
/// - 遇到 Cloudflare 會丟出 CfChallengeException（上層會跳驗證頁）
class DeclarativeSource implements NovelSource {
  final SourceDef def;
  final HttpService _http;
  DeclarativeSource(this.def, this._http);

  @override
  String get id => 'def:${def.id}';

  @override
  String get name => def.name;

  @override
  String get userAgent => HttpService.desktopUa;

  @override
  String get baseUrl => 'https://${def.hosts.isNotEmpty ? def.hosts.first : ''}';

  @override
  List<RankingBoard> get boards => [
        for (var i = 0; i < def.boards.length; i++)
          RankingBoard(id: 'b$i', name: def.boards[i].name, url: def.boards[i].url),
      ];

  // ===================== 網域與網址 =====================

  bool allowsHost(Uri uri) {
    for (final h in [...def.hosts, ...def.extraHosts]) {
      if (hostMatches(uri, h)) return true;
    }
    return false;
  }

  String? keyOf(String url) {
    if (def.bookUrlPattern.trim().isEmpty) return null;
    try {
      final uri = Uri.tryParse(url);
      final target = (uri != null && uri.path.isNotEmpty) ? uri.path : url;
      return RegExp(def.bookUrlPattern).firstMatch(target)?.group(1);
    } catch (_) {
      return null;
    }
  }

  String _fill(String template, {String? key, String? chapter}) {
    var t = template;
    if (key != null) t = t.replaceAll('{key}', Uri.encodeComponent(key));
    if (chapter != null) t = t.replaceAll('{chapter}', Uri.encodeComponent(chapter));
    return t;
  }

  String _bookUrl(String bookKey) =>
      def.bookUrlTemplate.trim().isEmpty ? bookKey : _fill(def.bookUrlTemplate, key: keyOf(bookKey));

  String _tocUrl(String bookKey) =>
      def.tocUrlTemplate.trim().isEmpty ? bookKey : _fill(def.tocUrlTemplate, key: keyOf(bookKey));

  @override
  String? matchBookKey(Uri uri) {
    if (uri.scheme != 'http' && uri.scheme != 'https') return null;
    if (!allowsHost(uri)) return null;
    final p = def.bookUrlPattern.trim();
    if (p.isNotEmpty) {
      try {
        if (!RegExp(p).hasMatch(uri.path)) return null;
      } catch (_) {
        return null;
      }
    }
    final raw = uri.replace(fragment: '').toString();
    final book = _bookUrl(raw);
    return book.isEmpty ? raw : book;
  }

  @override
  String? matchChapterKey(Uri uri) {
    if (!allowsHost(uri)) return null;
    final p = def.chapterUrlPattern.trim();
    if (p.isEmpty) return null;
    try {
      return RegExp(p).firstMatch(uri.path)?.group(1);
    } catch (_) {
      return null;
    }
  }

  // ===================== 書源查詢 =====================

  Future<String> _fetch(String url) => fetchAny(url, _http);

  Element? _query(Document doc, String selector) {
    final s = selector.trim();
    if (s.isEmpty) return null;
    try {
      return doc.querySelector(s);
    } catch (_) {
      return null;
    }
  }

  /// 支援 `selector@attr`：讀屬性（例如 `meta[property="og:image"]@content`）
  String _pick(Document doc, String spec) {
    final s = spec.trim();
    if (s.isEmpty) return '';
    Element? el;
    String? attr;
    final at = s.lastIndexOf('@');
    if (at > 1) {
      final maybe = s.substring(at + 1);
      if (RegExp(r'^[A-Za-z][A-Za-z-]*$').hasMatch(maybe)) {
        attr = maybe;
        el = _query(doc, s.substring(0, at));
      }
    }
    el ??= _query(doc, s);
    if (el == null) return '';
    if (attr != null) return (el.attributes[attr] ?? '').trim();
    return el.text.trim();
  }

  @override
  Future<Book> bookDetail(String bookKey) async {
    Document doc;
    final bookUrl = _bookUrl(bookKey);
    try {
      doc = html_parser.parse(await _fetch(bookUrl));
    } catch (_) {
      doc = html_parser.parse(await _fetch(_tocUrl(bookKey)));
    }
    final title = _pick(doc, def.titleSelector);
    final cover = _pick(doc, def.coverSelector);
    final coverAbs = cover.isEmpty ? null : absoluteUrl(bookUrl, cover);
    return Book(
      sourceId: id,
      bookKey: bookKey,
      title: title.isNotEmpty ? title : guessTitle(doc),
      author: _orNull(_pick(doc, def.authorSelector)) ?? guessAuthor(doc),
      intro: _orNull(_pick(doc, def.introSelector)) ?? guessIntro(doc),
      coverUrl: (coverAbs != null && allowsHost(Uri.parse(coverAbs)))
          ? coverAbs
          : (def.coverSelector.trim().isEmpty ? guessCover(doc, bookUrl) : null),
    );
  }

  String? _orNull(String s) => s.trim().isEmpty ? null : s.trim();

  /// 抓目錄（支援分頁與「書本頁→目錄頁」樣板）
  Future<List<ChapterLink>> collectToc(String bookKey) async {
    final out = <ChapterLink>[];
    final seen = <String>{};
    final tried = <String>{};

    Future<void> crawl(String start) async {
      var pageUrl = start;
      var pages = 0;
      while (pageUrl.isNotEmpty && tried.add(pageUrl) && pages++ < 30) {
        final doc = html_parser.parse(await _fetch(pageUrl));
        for (final l in collectChapterLinks(doc, def.chapterListSelector, pageUrl,
            allowHost: allowsHost)) {
          if (seen.add(l.url)) out.add(l);
        }
        final nextSel = def.nextPageSelector.trim();
        if (nextSel.isEmpty) break;
        final next = _query(doc, nextSel);
        final href = (next?.attributes['href'] ?? '').trim();
        final abs = href.isEmpty ? null : absoluteUrl(pageUrl, href);
        if (abs == null || tried.contains(abs)) break;
        pageUrl = abs;
      }
    }

    final start = _tocUrl(bookKey);
    await crawl(start);
    if (out.length < 3 && start != bookKey) await crawl(bookKey);
    if (out.length < 3) {
      try {
        final doc = html_parser.parse(await _fetch(bookKey));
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
    var i = 0;
    return [
      for (final l in ordered)
        ChapterRef(key: l.url, url: l.url, title: l.title, index: i++)
    ];
  }

  @override
  Future<ChapterContent> chapterContent(
      String bookKey, String chapterKey) async {
    var url = chapterKey.startsWith('http')
        ? chapterKey
        : (absoluteUrl(bookKey, chapterKey) ?? bookKey);
    final tpl = def.chapterUrlTemplate.trim();
    if (tpl.isNotEmpty) {
      final chId = matchChapterKey(Uri.tryParse(url) ?? Uri.parse(bookKey));
      final k = keyOf(bookKey);
      if (k != null && chId != null) {
        url = _fill(tpl, key: k, chapter: chId);
      }
    }
    final target = Uri.tryParse(url);
    if (target == null || !allowsHost(target)) {
      throw FetchException('這個章節的網址不在書源允許的網域內，已略過：$url');
    }
    final doc = html_parser.parse(await _fetch(url));
    final el = _query(doc, def.contentSelector) ?? doc.body;
    if (el == null) throw FetchException('${def.name}：抓不到這一章的內容');

    for (final sel in def.stripSelectors) {
      for (final n in el.querySelectorAll(sel).toList()) {
        n.remove();
      }
    }
    final paragraphs = cleanParagraphs(el.innerHtml);
    final title = _orNull(_pick(doc, def.titleSelector)) ??
        (doc.querySelector('h1')?.text.trim() ?? '');
    dropTitleParagraph(paragraphs, title);
    if (paragraphs.isEmpty) {
      throw FetchException('${def.name}：這一章抓不到內文（網站版面可能改變，請更新書源設定檔）');
    }
    return ChapterContent(title: title.isEmpty ? '章節' : title, paragraphs: paragraphs);
  }

  // ===================== 搜尋 =====================

  @override
  Future<List<SearchResultItem>> search(String keyword) async {
    final s = def.search;
    if (s == null || s.url.trim().isEmpty) return const [];
    Map<String, String> params() => {
          for (final e in s.params.entries)
            e.key: e.value.replaceAll('{keyword}', keyword)
        };
    String html;
    if (s.method == 'post') {
      html = await fetchAnyPost(s.url, params(), _http);
    } else {
      final uri = Uri.parse(s.url);
      final q = {...uri.queryParameters, ...params()};
      html = await _fetch(uri.replace(queryParameters: q).toString());
    }
    final doc = html_parser.parse(html);
    final pattern = s.resultLinkPattern.trim().isEmpty
        ? def.bookUrlPattern
        : s.resultLinkPattern;
    final re = pattern.trim().isEmpty ? null : RegExp(pattern);
    final out = <SearchResultItem>[];
    final seen = <String>{};
    for (final a in doc.querySelectorAll('a')) {
      final href = (a.attributes['href'] ?? '').trim();
      if (href.isEmpty || href.startsWith('#')) continue;
      final abs = absoluteUrl(s.url, href);
      if (abs == null || !allowsHost(Uri.parse(abs))) continue;
      String? key;
      if (re != null) {
        key = re.firstMatch(Uri.parse(abs).path)?.group(1);
      }
      key ??= keyOf(abs);
      if (key == null) continue;
      final title = a.text.trim();
      if (title.isEmpty || title.length > 60 || !seen.add(key)) continue;
      out.add(SearchResultItem(sourceId: id, bookKey: abs, title: title));
    }
    return out;
  }

  // ===================== 榜單 =====================

  @override
  Future<List<SearchResultItem>> loadBoard(RankingBoard board,
      {int page = 1}) async {
    final idx = int.tryParse(board.id.replaceFirst('b', '')) ?? -1;
    if (idx < 0 || idx >= def.boards.length) return const [];
    final b = def.boards[idx];
    final doc = html_parser.parse(await _fetch(b.url));

    final items = b.itemSelector.trim().isEmpty
        ? <Element>[doc.documentElement ?? doc.body!]
        : (() {
            try {
              return doc.querySelectorAll(b.itemSelector.trim());
            } catch (_) {
              return <Element>[];
            }
          })();

    final out = <SearchResultItem>[];
    final seen = <String>{};
    for (final it in items) {
      Element? a;
      try {
        a = it.querySelector(b.linkSelector.trim().isEmpty ? 'a' : b.linkSelector.trim());
      } catch (_) {
        a = null;
      }
      a ??= it.localName?.toLowerCase() == 'a' ? it : it.querySelector('a');
      final href = (a?.attributes['href'] ?? '').trim();
      if (a == null || href.isEmpty) continue;
      final abs = absoluteUrl(b.url, href);
      if (abs == null) continue;
      final key = keyOf(abs);
      if (key == null || !seen.add(key)) continue;
      out.add(SearchResultItem(
        sourceId: id,
        bookKey: abs,
        title: a.text.trim(),
        coverUrl: it.querySelector('img')?.attributes['src'],
      ));
    }
    return out;
  }
}
