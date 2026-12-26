import 'package:html/dom.dart';
import 'package:html/parser.dart' as html_parser;

import '../models/models.dart';
import '../services/http_service.dart';
import 'custom_parse.dart';
import 'hant.dart';
import 'novel_source.dart';
import 'source_utils.dart';

/// 69書吧（www.69shuba.com）
///
/// 站台特性（2026-10 實測）：
/// - 有 Cloudflare 保護 → 抓取一律走 [fetchAny]／[fetchAnyPost]
///   （內建瀏覽器優先：可通過驗證、且能把 GBK 頁面正確解碼成 Unicode）
/// - 書籍頁有 og:novel:* metadata（書名／作者／分類／狀態／簡介／封面／最新章）
/// - 完整目錄在 `/book/<id>/`：`#catalog ul` 內一整串 `/txt/<id>/<章節id>` 連結
/// - 章節內文在 `div.txtnav`（前面有 h1 標題、.txtinfo 日期作者、廣告區塊要剔除）
/// - 搜尋是 POST `/modules/article/search.php`（searchkey + searchtype=articlename）
class ShubaSource implements NovelSource {
  static const String base = 'https://www.69shuba.com';

  static final RegExp _bookHref = RegExp(r'/book/(\d+)\.htm');
  static final RegExp _bookPathRe = RegExp(r'/book/(\d+)/?$');
  static final RegExp _chapterHref = RegExp(r'/txt/(\d+)/(\d+)');

  final HttpService _http;
  ShubaSource(this._http);

  /// 站台內容是簡體 → 全部輸出轉成繁體台灣用語（離線 OpenCC 字典）
  String _t(String s) => Hant.toTraditional(s);
  String? _tn(String? s) => s == null ? null : Hant.toTraditional(s);

  @override
  String get id => 'shuba';

  @override
  String get name => '69書吧 (69shuba)';

  @override
  String get userAgent => HttpService.desktopUa;

  @override
  String get baseUrl => base;

  @override
  List<RankingBoard> get boards => [
        RankingBoard(id: 'hot', name: '點擊榜', url: '$base/novels/hot'),
        RankingBoard(id: 'full', name: '完本小說', url: '$base/novels/full'),
        RankingBoard(id: 'class', name: '小說分類', url: '$base/novels/class/0.htm'),
      ];

  Future<String> _fetch(String url) => fetchAny(url, _http);

  /// 網域必須正好是 69shuba.com 或其子網域
  static bool _isHost(Uri uri) => hostMatches(uri, '69shuba.com');

  @override
  String? matchBookKey(Uri uri) {
    if (!_isHost(uri)) return null;
    final m = _bookHref.firstMatch(uri.path) ?? _bookPathRe.firstMatch(uri.path);
    return m?.group(1);
  }

  @override
  String? matchChapterKey(Uri uri) {
    if (!_isHost(uri)) return null;
    final m = _chapterHref.firstMatch(uri.path);
    return m?.group(2);
  }

  // ===================== 搜尋 =====================

  @override
  Future<List<SearchResultItem>> search(String keyword) async {
    final html = await fetchAnyPost(
      '$base/modules/article/search.php',
      {'searchkey': keyword, 'searchtype': 'articlename'},
      _http,
    );
    final doc = html_parser.parse(html);
    final out = <SearchResultItem>[];
    final seen = <String>{};
    for (final a in doc.querySelectorAll('a')) {
      final m = _bookHref.firstMatch((a.attributes['href'] ?? '').trim());
      if (m == null) continue;
      final key = m.group(1)!;
      final title = a.text.trim();
      if (title.isEmpty || title.length > 60) continue;
      if (!seen.add(key)) continue;
      final row = _closestRow(a);
      final labels = row?.querySelectorAll('.labelbox label') ?? const <Element>[];
      out.add(SearchResultItem(
        sourceId: id,
        bookKey: key,
        title: _t(title),
        author: labels.isNotEmpty ? _t(labels.first.text.trim()) : null,
        status: labels.length > 1 ? _t(labels[1].text.trim()) : null,
        coverUrl: row?.querySelector('img')?.attributes['src'],
      ));
    }
    return out;
  }

  /// 從連結往上找最近的清單列（li / tr），方便取作者、封面
  Element? _closestRow(Element a) {
    var p = parentElement(a);
    var guard = 0;
    while (p != null && guard++ < 6) {
      final n = p.localName?.toLowerCase();
      if (n == 'li' || n == 'tr') return p;
      p = parentElement(p);
    }
    return null;
  }

  // ===================== 榜單 =====================

  @override
  Future<List<SearchResultItem>> loadBoard(RankingBoard board,
      {int page = 1}) async {
    final doc = html_parser.parse(await _fetch(board.url));
    final items = doc.querySelectorAll('#article_list_content li');
    final scope = items.isNotEmpty ? items : doc.querySelectorAll('li');
    final out = <SearchResultItem>[];
    final seen = <String>{};
    for (final li in scope) {
      final a = li.querySelector('h3 a') ?? li.querySelector('a');
      final m = _bookHref.firstMatch((a?.attributes['href'] ?? '').trim());
      if (m == null || a == null) continue;
      final key = m.group(1)!;
      if (!seen.add(key)) continue;
      final labels = li.querySelectorAll('.labelbox label');
      out.add(SearchResultItem(
        sourceId: id,
        bookKey: key,
        title: _t(a.text.trim()),
        author: labels.isNotEmpty ? _t(labels.first.text.trim()) : null,
        status: labels.length > 1 ? _t(labels[1].text.trim()) : null,
        coverUrl: li.querySelector('img')?.attributes['src'],
        intro: _tn(li.querySelector('ol')?.text.trim()),
      ));
    }
    return out;
  }

  // ===================== 書籍資訊 =====================

  String _meta(Document doc, String property) =>
      doc.querySelector('meta[property="$property"]')?.attributes['content']?.trim() ??
      '';

  String? _nullable(String s) => s.isEmpty ? null : s;

  @override
  Future<Book> bookDetail(String bookKey) async {
    final doc = html_parser.parse(await _fetch('$base/book/$bookKey.htm'));
    final name = _meta(doc, 'og:novel:book_name');
    final title = name.isNotEmpty
        ? name
        : (doc.querySelector('h1')?.text.trim() ?? '(未命名)');
    return Book(
      sourceId: id,
      bookKey: bookKey,
      title: _t(title),
      author: _tn(_nullable(_meta(doc, 'og:novel:author'))),
      category: _tn(_nullable(_meta(doc, 'og:novel:category'))),
      status: _tn(_nullable(_meta(doc, 'og:novel:status'))),
      intro: _tn(_nullable(_meta(doc, 'og:description'))),
      coverUrl: _nullable(_meta(doc, 'og:image')),
    );
  }

  // ===================== 目錄 =====================

  @override
  Future<List<ChapterRef>> loadToc(String bookKey,
      {int knownChapterCount = 0}) async {
    // 完整目錄頁 /book/<id>/；失敗才退回書本頁（只有最新幾章）
    String html;
    try {
      html = await _fetch('$base/book/$bookKey/');
    } catch (_) {
      html = await _fetch('$base/book/$bookKey.htm');
    }
    final doc = html_parser.parse(html);

    final links = <ChapterLink>[];
    final seen = <String>{};
    for (final a in doc.querySelectorAll('a')) {
      final m = _chapterHref.firstMatch((a.attributes['href'] ?? '').trim());
      if (m == null || m.group(1) != bookKey) continue;
      final ck = m.group(2)!;
      final title = a.text.trim();
      if (title.isEmpty || title.length > 60) continue;
      if (!seen.add(ck)) continue;
      links.add(ChapterLink('$base/txt/$bookKey/$ck', _t(title)));
    }

    // 目錄頁是第 1 章 → 最新章；若來源相反會自動翻正
    final ordered = fixChapterOrder(links);
    var i = 0;
    return [
      for (final l in ordered)
        ChapterRef(key: _chapterIdOf(l.url) ?? l.url, url: l.url, title: l.title, index: i++)
    ];
  }

  String? _chapterIdOf(String url) =>
      _chapterHref.firstMatch(Uri.parse(url).path)?.group(2);

  // ===================== 章節內文 =====================

  @override
  Future<ChapterContent> chapterContent(
      String bookKey, String chapterKey) async {
    final doc = html_parser
        .parse(await _fetch('$base/txt/$bookKey/$chapterKey'));

    final title = doc.querySelector('h1')?.text.trim() ??
        doc.querySelector('title')?.text.trim() ??
        '';

    final el = doc.querySelector('div.txtnav') ?? doc.body;

    // 剔除標題、日期作者、廣告與腳本區塊，只留內文
    final content = finishChapter(
      el,
      title: _t(title),
      missingMessage: '69書吧：抓不到這一章的內容',
      emptyMessage: '69書吧：這一章抓不到內文（網站版面可能改變）',
      stripSelectors: const [
        'h1',
        '.txtinfo',
        '#txtright',
        '.contentadv',
        '.bottom-ad',
        'script',
        'style',
      ],
    );
    // 簡體 → 繁體（台灣用語）；標題已在上面轉過
    return ChapterContent(
      title: content.title,
      paragraphs: [for (final p in content.paragraphs) _t(p)],
    );
  }
}
