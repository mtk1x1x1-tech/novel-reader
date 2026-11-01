import 'package:html/dom.dart' as dom;
import 'package:html/parser.dart' as html_parser;

import '../models/models.dart';
import '../services/http_service.dart';
import 'clean.dart';
import 'novel_source.dart';

/// 台灣小說網手機版 m.xsw.tw（UTF-8、繁體、內文明文）
class XswSource implements NovelSource {
  static const String base = 'https://m.xsw.tw';
  static const int perPage = 20; // 目錄每頁章節數

  final HttpService _http;
  XswSource(this._http);

  @override
  String get id => 'xsw';
  @override
  String get name => '台灣小說網 (xsw.tw)';
  @override
  String get userAgent => HttpService.mobileUa;

  @override
  String get baseUrl => base;

  @override
  Future<List<SearchResultItem>> search(String keyword) async {
    final html = await _http.postForm(
      '$base/modules/article/wap_search.php',
      {'searchkey': keyword, 'type': 'articlename'},
      userAgent: userAgent,
      referer: '$base/',
    );
    return _parseBookBoxes(html_parser.parse(html));
  }

  /// 解析 .bookbox 區塊（搜尋結果、完本榜共用）
  List<SearchResultItem> _parseBookBoxes(dom.Document doc) {
    final results = <SearchResultItem>[];
    for (final box in doc.querySelectorAll('.bookbox')) {
      final a = box.querySelector('.bookname a');
      final href = a?.attributes['href'];
      final km = href == null ? null : RegExp(r'/(\d+)/?').firstMatch(href);
      if (a == null || km == null) continue;
      final authorRaw = box.querySelector('.author')?.text.trim();
      final latest = box.querySelector('.update a')?.text.trim();
      var intro = box.querySelector('.intro_line')?.text.trim() ?? '';
      if (intro.startsWith('簡介：')) intro = intro.substring(3).trim();
      results.add(SearchResultItem(
        sourceId: id,
        bookKey: km.group(1)!,
        title: a.text.trim(),
        author: authorRaw?.startsWith('作者：') == true ? authorRaw!.substring(3).trim() : authorRaw,
        latestChapter: latest,
        coverUrl: box.querySelector('.bookimg img')?.attributes['src'],
        intro: intro.isEmpty ? null : intro,
      ));
    }
    return results;
  }

  @override
  List<RankingBoard> get boards => [
        RankingBoard(id: 'hot', name: '熱門小說', url: '$base/hot.html'),
        RankingBoard(id: 'quanben', name: '完本小說', url: '$base/quanben.html'),
        RankingBoard(id: 'all', name: '小說大全', url: '$base/all.html'),
      ];

  @override
  Future<List<SearchResultItem>> loadBoard(RankingBoard board, {int page = 1}) async {
    final html = await _http.get(board.url, userAgent: userAgent, referer: '$base/');
    final doc = html_parser.parse(html);
    // 完本榜：與搜尋結果同樣的 .bookbox 結構
    final boxes = _parseBookBoxes(doc);
    if (boxes.isNotEmpty) return boxes;
    // 熱門/大全：單紮的 li > a 書名清單（過濾站外廣告連結）
    final items = <SearchResultItem>[];
    for (final a in doc.querySelectorAll('div.article ul li a')) {
      final href = a.attributes['href'] ?? '';
      final km = RegExp(r'^/(\d+)/?$').firstMatch(href);
      if (km == null) continue;
      items.add(SearchResultItem(
        sourceId: id,
        bookKey: km.group(1)!,
        title: a.text.trim(),
      ));
    }
    return items;
  }

  @override
  Future<Book> bookDetail(String bookKey) async {
    final html = await _http.get('$base/$bookKey/', userAgent: userAgent);
    final doc = html_parser.parse(html);
    final block = doc.querySelector('.block_txt2');
    String? author, category, status;
    block?.querySelectorAll('p').forEach((p) {
      final t = p.text.trim();
      if (t.startsWith('作者：')) {
        author = t.substring(3).trim();
      } else if (t.startsWith('分類：')) {
        category = t.substring(3).trim();
      } else if (t.startsWith('狀態：')) {
        status = t.substring(3).trim();
      }
    });
    return Book(
      sourceId: id,
      bookKey: bookKey,
      title: (block?.querySelector('h2')?.text ?? '(未知書名)').trim(),
      author: author,
      category: category,
      status: status,
      intro: doc.querySelector('.intro_info')?.text.trim(),
      coverUrl: doc.querySelector('.block_img2 img')?.attributes['src'],
    );
  }

  /// 解析單頁目錄；[page] 為 1 起算頁碼，用來計算章節全域順序
  List<ChapterRef> _parseTocPage(String html, String bookKey, int page) {
    final doc = html_parser.parse(html);
    final out = <ChapterRef>[];
    final items = doc.querySelectorAll('ul.chapter li a');
    for (final a in items) {
      final href = a.attributes['href'];
      if (href == null) continue;
      final km = RegExp(r'/(\d+)/(\d+)\.html').firstMatch(href);
      if (km == null) continue;
      out.add(ChapterRef(
        key: km.group(2)!,
        url: href.startsWith('http') ? href : '$base$href',
        title: a.text.trim(),
        index: (page - 1) * perPage + out.length,
      ));
    }
    return out;
  }

  int? _totalPages(String firstPageHtml) {
    final doc = html_parser.parse(firstPageHtml);
    final href = doc.querySelector('div.page a.ngroup')?.attributes['href'];
    if (href == null) return null;
    final m = RegExp(r'page-(\d+)\.html').firstMatch(href);
    final n = m == null ? null : int.tryParse(m.group(1)!);
    // 頁數來自遠端頁面 → 必須夾限，避免被超大數字拖垮
    return n?.clamp(1, 1000);
  }

  /// 書本頁「最新章節」區塊的章節連結。
  /// 這個站的目錄分頁（page-N.html）有時會落後於最新章節，
  /// 只讀分頁會看不到剛更新的章。
  List<ChapterRef> _parseLatest(String html, String bookKey) {
    final doc = html_parser.parse(html);
    final out = <ChapterRef>[];
    final re = RegExp('/$bookKey/(\\d+)\\.html');
    final seen = <String>{};
    for (final a in doc.querySelectorAll('a')) {
      final href = (a.attributes['href'] ?? '').trim();
      final m = re.firstMatch(href);
      if (m == null) continue;
      final key = m.group(1)!;
      if (!seen.add(key)) continue;
      out.add(ChapterRef(
        key: key,
        url: href.startsWith('http') ? href : '$base$href',
        title: a.text.trim(),
        index: 0,
      ));
    }
    return out;
  }

  Future<List<ChapterRef>> _latestChapters(String bookKey) async {
    try {
      final html = await _http.get('$base/$bookKey/',
          userAgent: userAgent, referer: '$base/');
      return _parseLatest(html, bookKey);
    } catch (_) {
      return const [];
    }
  }

  /// 把書本頁的最新章節併到目錄尾端（只收「章節 id 大於目錄最後一章」且尚未存在的）
  List<ChapterRef> _mergeLatest(List<ChapterRef> toc, List<ChapterRef> latest) {
    if (latest.isEmpty) return toc;
    final have = {for (final c in toc) c.key};
    final lastId = toc.isEmpty ? 0 : (int.tryParse(toc.last.key) ?? 0);
    final add = latest
        .where((c) =>
            !have.contains(c.key) && (int.tryParse(c.key) ?? 0) > lastId)
        .toList()
      ..sort((a, b) =>
          (int.tryParse(a.key) ?? 0).compareTo(int.tryParse(b.key) ?? 0));
    if (add.isEmpty) return toc;
    return [...toc, ...add];
  }

  Future<String> _fetchTocPage(String bookKey, int page) => _http.get(
        '$base/$bookKey/page-$page.html',
        userAgent: userAgent,
        referer: '$base/$bookKey/',
      );

  @override
  Future<List<ChapterRef>> loadToc(String bookKey, {int knownChapterCount = 0}) async {
    final first = await _fetchTocPage(bookKey, 1);
    final totalPages = _totalPages(first) ?? 1;
    // 書本頁的最新章節（分頁目錄可能落後，這裡補齊）
    final latest = await _latestChapters(bookKey);

    if (knownChapterCount > 0) {
      // 檢查更新：只需要「最後一個已知章節所在頁」之後的頁面
      final startPage = ((knownChapterCount - 1) ~/ perPage) + 1;
      final pages = <int>[];
      for (var p = startPage; p <= totalPages; p++) {
        pages.add(p);
      }
      final tail = <ChapterRef>[];
      // 依序抓（維持順序）
      for (final p in pages) {
        final html = p == 1 ? first : await _fetchTocPage(bookKey, p);
        tail.addAll(_parseTocPage(html, bookKey, p));
      }
      final merged = _mergeLatest(tail, latest);
      final out = <ChapterRef>[];
      for (var i = 0; i < merged.length; i++) {
        final idx = (startPage - 1) * perPage + i;
        if (idx >= knownChapterCount) {
          out.add(ChapterRef(
            key: merged[i].key,
            url: merged[i].url,
            title: merged[i].title,
            index: idx,
          ));
        }
      }
      return out;
    }

    // 全量載入：第 1 頁已有，其餘併發批次抓取後依序合併
    final all = _parseTocPage(first, bookKey, 1);
    if (totalPages > 1) {
      final pages = List.generate(totalPages - 1, (i) => i + 2);
      final results = <int, List<ChapterRef>>{};
      const batchSize = 6;
      for (var i = 0; i < pages.length; i += batchSize) {
        final batch = pages.skip(i).take(batchSize).toList();
        final fetched = await Future.wait(batch.map((p) async {
          final html = await _fetchTocPage(bookKey, p);
          return MapEntry(p, _parseTocPage(html, bookKey, p));
        }));
        for (final e in fetched) {
          results[e.key] = e.value;
        }
      }
      for (final p in pages) {
        all.addAll(results[p] ?? const []);
      }
    }
    // 補上分頁目錄尚未收錄的最新章節
    final merged = _mergeLatest(all, latest);
    // 重新編號（保險：以實際順序為準）
    return [
      for (var i = 0; i < merged.length; i++)
        ChapterRef(key: merged[i].key, url: merged[i].url, title: merged[i].title, index: i)
    ];
  }

  @override
  Future<ChapterContent> chapterContent(String bookKey, String chapterKey) async {
    final html = await _http.get(
      '$base/$bookKey/$chapterKey.html',
      userAgent: userAgent,
      referer: '$base/$bookKey/page-1.html',
    );
    final doc = html_parser.parse(html);
    final title = (doc.querySelector('#nr_title')?.text ?? '').trim();
    final buf = StringBuffer();
    // 這站有時 > 9 區塊（廣告插入導致 id 連續但會空缺），改為「連續找不到 3 個就停」
    var consecutiveMissing = 0;
    for (var i = 1; ; i++) {
      final el = doc.querySelector('#nr$i');
      if (el == null) {
        consecutiveMissing++;
        if (consecutiveMissing >= 3) break;
        continue;
      }
      consecutiveMissing = 0;
      buf.writeln(el.innerHtml);
    }
    if (buf.isEmpty) {
      throw FetchException('找不到章節內容（版面可能變更）');
    }
    final paragraphs = cleanParagraphs(buf.toString());
    dropTitleParagraph(paragraphs, title);
    return ChapterContent(title: title, paragraphs: paragraphs);
  }

  /// 只去掉「開頭」的 www.（舊寫法 replaceAll 會把 `wwwxsw.tw` 也變成 `xsw.tw`）
  static String _hostOf(Uri uri) =>
      uri.host.toLowerCase().replaceFirst(RegExp(r'^www\.'), '');

  @override
  String? matchBookKey(Uri uri) {
    final host = _hostOf(uri);
    if (host != 'm.xsw.tw' && host != 'xsw.tw') return null;
    if (host == 'm.xsw.tw') {
      // /{bookId}/...
      final m = RegExp(r'^/(\d+)(?:/|$)').firstMatch(uri.path);
      return m?.group(1);
    }
    // www.xsw.tw /book/{id}/...
    final m = RegExp(r'^/book/(\d+)').firstMatch(uri.path);
    return m?.group(1);
  }

  @override
  String? matchChapterKey(Uri uri) {
    final host = _hostOf(uri);
    if (host != 'm.xsw.tw' && host != 'xsw.tw') return null;
    final m = RegExp(r'/(\d+)/(\d+)\.html').firstMatch(uri.path);
    return m?.group(2);
  }
}
