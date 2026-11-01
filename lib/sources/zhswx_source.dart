import 'package:html/dom.dart' as dom;
import 'package:html/parser.dart' as html_parser;

import '../models/models.dart';
import '../services/http_service.dart';
import 'clean.dart';
import 'novel_source.dart';

/// 宙斯小說網 tw.zhswx.com（UTF-8、繁體、無反爬、憑證鏈完整）
class ZhswxSource implements NovelSource {
  static const String base = 'https://tw.zhswx.com';

  final HttpService _http;
  ZhswxSource(this._http);

  @override
  String get id => 'zhswx';
  @override
  String get name => '宙斯小說 (zhswx.com)';
  @override
  String get userAgent => HttpService.desktopUa;

  @override
  String get baseUrl => base;

  /// 解析「列表表格」頁（搜尋結果 / 分類 / 全本 / 更新列表 共用版型）
  List<SearchResultItem> _parseListRows(dom.Document doc) {
    final items = <SearchResultItem>[];
    for (final tr in doc.querySelectorAll('table.updating tr')) {
      final a = tr.querySelector('td.td2 a');
      final href = a?.attributes['href'];
      final km = href == null ? null : RegExp(r'/book/(\d+)\.html').firstMatch(href);
      if (a == null || km == null) continue;
      final latest = tr.querySelector('td.td3 a')?.text.trim();
      final author = tr.querySelector('td.td4')?.text.trim();
      final cat = tr.querySelector('td.td1 a')?.text.trim();
      items.add(SearchResultItem(
        sourceId: id,
        bookKey: km.group(1)!,
        title: a.text.trim(),
        author: (author == null || author.isEmpty) ? null : author,
        latestChapter: latest,
        status: cat,
      ));
    }
    return items;
  }

  @override
  Future<List<SearchResultItem>> search(String keyword) async {
    final html = await _http.get('$base/list/${Uri.encodeComponent(keyword)}.html',
        userAgent: userAgent, referer: '$base/');
    return _parseListRows(html_parser.parse(html));
  }

  @override
  List<RankingBoard> get boards => [
        RankingBoard(id: 'top', name: '點擊排行', url: '$base/'),
        RankingBoard(id: 'new', name: '最新入庫', url: '$base/new/info_1.html'),
        RankingBoard(id: 'full', name: '全本', url: '$base/list/全本.html'),
        RankingBoard(id: 'xuanhuan', name: '玄幻', url: '$base/list/玄幻.html'),
        RankingBoard(id: 'dushi', name: '都市', url: '$base/list/都市.html'),
        RankingBoard(id: 'xianxia', name: '仙俠', url: '$base/list/仙俠.html'),
      ];

  @override
  Future<List<SearchResultItem>> loadBoard(RankingBoard board, {int page = 1}) async {
    final html = await _http.get(board.url, userAgent: userAgent, referer: '$base/');
    final doc = html_parser.parse(html);
    if (board.id == 'top') {
      // 首頁 <ol> 的點擊排行榜：title 屬性格式為「書名 作者」
      final items = <SearchResultItem>[];
      for (final li in doc.querySelectorAll('ol li')) {
        final a = li.querySelector('a[href*="/book/"]');
        final href = a?.attributes['href'];
        final km = href == null ? null : RegExp(r'/book/(\d+)\.html').firstMatch(href);
        if (a == null || km == null) continue;
        final titleAttr = a.attributes['title']?.trim() ?? a.text.trim();
        final parts = titleAttr.split(' ');
        items.add(SearchResultItem(
          sourceId: id,
          bookKey: km.group(1)!,
          title: parts.first.trim(),
          author: parts.length > 1 ? parts.sublist(1).join(' ').trim() : null,
        ));
      }
      return items;
    }
    return _parseListRows(doc);
  }

  @override
  Future<Book> bookDetail(String bookKey) async {
    final html = await _http.get('$base/book/$bookKey.html', userAgent: userAgent);
    final doc = html_parser.parse(html);
    final title = doc.querySelector('#novel_title h1')?.text.trim() ?? '';
    final author =
        RegExp(r'【作[\s\u3000]*者】[\s\S]*?<a[^>]*>([^<]+)</a>').firstMatch(html)?.group(1)?.trim();
    final category =
        RegExp(r'【分[\s\u3000]*類】[\s\S]*?<a[^>]*>([^<]+)</a>').firstMatch(html)?.group(1)?.trim();
    var intro = RegExp(r'【內容簡介】([\s\S]*?)<div id="novel_toolbar"')
            .firstMatch(html)
            ?.group(1)
            ?.trim() ??
        '';
    intro = intro
        .replaceAll(RegExp(r'<br\s*/?>'), '\n')
        .replaceAll('<p/>', '')
        .replaceAll(RegExp(r'<[^>]+>'), '')
        .trim();
    // 封面：<img src="/images/zhsid/67710.jpg">（部分書用 /images/id/）
    String? cover;
    for (final img in doc.querySelectorAll('img')) {
      final src = img.attributes['src'] ?? '';
      final m = RegExp(r'^(?:https?://[^/]+)?/images/(?:zhsid|id)/\d+\.jpg').firstMatch(src);
      if (m != null) {
        cover = src.startsWith('http') ? src : '$base$src';
        break;
      }
    }
    return Book(
      sourceId: id,
      bookKey: bookKey,
      title: title.isEmpty ? '(未知書名)' : title,
      author: author,
      category: category,
      intro: intro.isEmpty ? null : intro,
      coverUrl: cover,
    );
  }

  @override
  Future<List<ChapterRef>> loadToc(String bookKey, {int knownChapterCount = 0}) async {
    // 單頁即全量目錄
    final html = await _http.get('$base/chapter/$bookKey.html', userAgent: userAgent);
    final doc = html_parser.parse(html);
    final chapters = <ChapterRef>[];
    for (final a in doc.querySelectorAll('a[href*="/read/"]')) {
      final href = a.attributes['href'] ?? '';
      final km = RegExp(r'/read/(\d+)_(\d+)\.html').firstMatch(href);
      if (km == null || km.group(1) != bookKey) continue;
      final key = km.group(2)!;
      if (chapters.any((c) => c.key == key)) continue;
      chapters.add(ChapterRef(
        key: key,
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
      '$base/read/${bookKey}_$chapterKey.html',
      userAgent: userAgent,
      referer: '$base/chapter/$bookKey.html',
    );
    final doc = html_parser.parse(html);
    final title = doc.querySelector('h1')?.text.trim() ?? '';
    // 內文 div 的特徵：style 含「font-size: 20px; line-height: 30px」
    String? inner;
    for (final div in doc.querySelectorAll('div')) {
      if ((div.attributes['style'] ?? '').contains('font-size: 20px')) {
        inner = div.innerHtml;
        break;
      }
    }
    if (inner == null) {
      throw FetchException('找不到章節內容（版面可能變更）');
    }
    final paragraphs = cleanParagraphs(inner);
    dropTitleParagraph(paragraphs, title);
    return ChapterContent(title: title, paragraphs: paragraphs);
  }

  /// 網域必須「正好是」zhswx.com 或其子網域，
  /// 不能用 contains（`zhswx.com.evil.com` 也會通過）
  static bool _isHost(Uri uri) {
    final h = uri.host.toLowerCase();
    return h == 'zhswx.com' || h.endsWith('.zhswx.com');
  }

  @override
  String? matchBookKey(Uri uri) {
    if (!_isHost(uri)) return null;
    final m = RegExp(r'/book/(\d+)\.html').firstMatch(uri.path) ??
        RegExp(r'/read/(\d+)_').firstMatch(uri.path) ??
        RegExp(r'/chapter/(\d+)\.html').firstMatch(uri.path);
    return m?.group(1);
  }

  @override
  String? matchChapterKey(Uri uri) {
    if (!_isHost(uri)) return null;
    final m = RegExp(r'/read/\d+_(\d+)\.html').firstMatch(uri.path);
    return m?.group(1);
  }
}
