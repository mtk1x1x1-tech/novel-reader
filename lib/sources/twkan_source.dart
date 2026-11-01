import 'package:html/parser.dart' as html_parser;

import '../models/models.dart';
import '../services/http_service.dart';
import 'clean.dart';
import 'novel_source.dart';

/// 台灣小說網 twkan.com（UTF-8、Cloudflare 驗證）
class TwkanSource implements NovelSource {
  static const String base = 'https://twkan.com';

  final HttpService _http;
  TwkanSource(this._http);

  @override
  String get id => 'twkan';
  @override
  String get name => '台灣小說網 (twkan.com)';
  @override
  String get userAgent => HttpService.desktopUa;

  @override
  String get baseUrl => base;

  @override
  Future<List<SearchResultItem>> search(String keyword) async {
    final html = await _http.postForm(
      '$base/search',
      {'searchkey': keyword, 'searchtype': 'all'},
      userAgent: userAgent,
    );
    final doc = html_parser.parse(html);
    final results = <SearchResultItem>[];
    for (final box in doc.querySelectorAll('.bookbox')) {
      final a = box.querySelector('h1 a');
      final href = a?.attributes['href'];
      final km = href == null ? null : RegExp(r'/book/(\d+)\.html').firstMatch(href);
      if (a == null || km == null) continue;
      final ps = box.querySelectorAll('div p');
      String? author, status;
      for (final p in ps) {
        final t = p.text.trim();
        if (t.startsWith('作者：')) author = t.substring(3).trim();
        if (t.contains('|')) status = t.split('|').last.trim();
      }
      results.add(SearchResultItem(
        sourceId: id,
        bookKey: km.group(1)!,
        title: a.text.trim(),
        author: author,
        status: status,
        coverUrl: box.querySelector('.bookimg2 img')?.attributes['src'],
      ));
    }
    return results;
  }

  @override
  List<RankingBoard> get boards => [
        RankingBoard(id: 'hot', name: '人氣榜', url: '$base/novels/weekvisit_0_0_1.html', paged: true),
        RankingBoard(id: 'vote', name: '推薦榜', url: '$base/novels/allvote_0_0_1.html', paged: true),
        RankingBoard(id: 'new', name: '新書榜', url: '$base/novels/newhot_0_0_1.html', paged: true),
        RankingBoard(id: 'full', name: '完本', url: '$base/novels/full'),
      ];

  @override
  Future<List<SearchResultItem>> loadBoard(RankingBoard board, {int page = 1}) async {
    var url = board.url;
    if (board.paged && page > 1) {
      url = url.replaceFirst(RegExp(r'_1\.html$'), '_$page.html');
    }
    final html = await _http.get(url, userAgent: userAgent);
    final doc = html_parser.parse(html);
    final items = <SearchResultItem>[];
    for (final li in doc.querySelectorAll('li')) {
      final a = li.querySelector('h3 a');
      final href = a?.attributes['href'];
      final km = href == null ? null : RegExp(r'/book/(\d+)\.html').firstMatch(href);
      if (a == null || km == null) continue;
      // 封面：懶載入屬性 data-src 優先
      final img = li.querySelector('img');
      var cover = img?.attributes['data-src'] ?? img?.attributes['src'];
      if (cover != null && cover.startsWith('/')) cover = '$base$cover';
      String? author;
      String? status;
      final labels = li.querySelectorAll('.labelbox label');
      if (labels.isNotEmpty) author = labels.first.text.trim();
      if (labels.length > 1) status = labels[1].text.trim();
      items.add(SearchResultItem(
        sourceId: id,
        bookKey: km.group(1)!,
        title: a.text.trim(),
        author: author,
        status: status,
        coverUrl: cover,
      ));
    }
    return items;
  }

  @override
  Future<Book> bookDetail(String bookKey) async {
    final html = await _http.get('$base/book/$bookKey.html', userAgent: userAgent);
    final doc = html_parser.parse(html);
    final box = doc.querySelector('.bookbox');
    final title = box?.querySelector('h1 a')?.text.trim() ?? doc.querySelector('h1')?.text.trim() ?? '(未知書名)';
    String? author, category, status;
    box?.querySelectorAll('div p').forEach((p) {
      final t = p.text.trim();
      if (t.startsWith('作者：')) {
        author = t.substring(3).trim();
      } else if (t.startsWith('分類：')) {
        category = t.substring(3).trim();
      } else if (t.contains('|')) {
        status = t.split('|').last.trim();
      }
    });
    final intro = box?.querySelector('.intro')?.text.trim() ??
        doc.querySelector('meta[name="description"]')?.attributes['content']?.trim();
    return Book(
      sourceId: id,
      bookKey: bookKey,
      title: title,
      author: author,
      category: category,
      status: status,
      intro: intro,
      coverUrl: box?.querySelector('.bookimg2 img')?.attributes['src'],
    );
  }

  @override
  Future<List<ChapterRef>> loadToc(String bookKey, {int knownChapterCount = 0}) async {
    // 單次請求即可拿到全部章節
    final html = await _http.get(
      '$base/ajax_novels/chapterlist/$bookKey.html',
      userAgent: userAgent,
      referer: '$base/book/$bookKey/index.html',
    );
    final doc = html_parser.parse(html);
    final chapters = <ChapterRef>[];
    for (final li in doc.querySelectorAll('li')) {
      final a = li.querySelector('a');
      final href = a?.attributes['href'];
      if (a == null || href == null) continue;
      final km = RegExp(r'/txt/\d+/(\d+)').firstMatch(href);
      if (km == null) continue;
      chapters.add(ChapterRef(
        key: km.group(1)!,
        url: href.startsWith('http') ? href : '$base$href',
        title: a.text.trim(),
        index: chapters.length,
      ));
    }
    return chapters;
  }

  @override
  Future<ChapterContent> chapterContent(String bookKey, String chapterKey) async {
    final html = await _http.get(
      '$base/txt/$bookKey/$chapterKey',
      userAgent: userAgent,
      referer: '$base/book/$bookKey/index.html',
    );
    final doc = html_parser.parse(html);
    final title = (doc.querySelector('.txtnav h1')?.text ?? doc.querySelector('h1')?.text ?? '').trim();
    final el = doc.querySelector('#txtcontent0');
    if (el == null) {
      throw FetchException('找不到章節內容（版面可能變更）');
    }
    final paragraphs = cleanParagraphs(el.innerHtml);
    dropTitleParagraph(paragraphs, title);
    return ChapterContent(title: title, paragraphs: paragraphs);
  }

  /// 網域必須「正好是」twkan.com 或其子網域，
  /// 不能用 contains（`twkan.com.evil.com` 也會通過）
  static bool _isHost(Uri uri) {
    final h = uri.host.toLowerCase();
    return h == 'twkan.com' || h.endsWith('.twkan.com');
  }

  @override
  String? matchBookKey(Uri uri) {
    if (!_isHost(uri)) return null;
    final m = RegExp(r'/book/(\d+)').firstMatch(uri.path) ??
        RegExp(r'/txt/(\d+)/').firstMatch(uri.path) ??
        RegExp(r'/chapterlist/(\d+)\.html').firstMatch(uri.path);
    return m?.group(1);
  }

  @override
  String? matchChapterKey(Uri uri) {
    if (!_isHost(uri)) return null;
    final m = RegExp(r'/txt/\d+/(\d+)').firstMatch(uri.path);
    return m?.group(1);
  }
}
