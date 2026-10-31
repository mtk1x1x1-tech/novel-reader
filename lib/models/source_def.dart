/// 書源設定檔（資料驅動的書源定義）
///
/// 目的：把「書源」變成**可匯入／匯出的資料**，而不是寫死在程式裡。
/// 開發者（或任何人）可以針對某個網站寫好一份設定檔，使用者匯入後
/// 就能直接使用，不需要自己猜 CSS 選擇器。
///
/// 格式版本：`novel-source/1`
///
/// ```json
/// {
///   "format": "novel-source/1",
///   "sources": [{
///     "id": "example",
///     "name": "範例小說網",
///     "hosts": ["example.com"],
///     "bookUrlPattern": "^/book/(\\d+)\\.htm$",
///     "tocUrlTemplate": "https://example.com/book/{key}/",
///     "chapterListSelector": "#catalog ul a",
///     "contentSelector": "div.txtnav",
///     "stripSelectors": ["h1", ".txtinfo"],
///     "titleSelector": "meta[property=\"og:novel:book_name\"]@content",
///     "sampleBookUrl": "https://example.com/book/90175.htm"
///   }]
/// }
/// ```
class SourceDef {
  /// 這份定義的內部 id（不含前綴；程式內會用 `def:<id>`）
  String id;
  String name;

  /// 允許的網域（不含 www.）
  List<String> hosts;

  /// 額外允許的網域（章節／封面可能在別的 CDN）
  List<String> extraHosts;

  /// 從「路徑」取出書 key 的 regex（含一個 capture group）
  String bookUrlPattern;

  /// 章節網址的辨識 regex（可空）
  String chapterUrlPattern;

  /// 書本網址樣板（含 {key}）；空 = 直接用使用者貼的網址
  String bookUrlTemplate;

  /// 目錄網址樣板（含 {key}）；空 = 用書本網址
  String tocUrlTemplate;

  /// 章節網址樣板（含 {key}/{chapter}）；空 = 用目錄中抓到的網址
  String chapterUrlTemplate;

  String chapterListSelector;
  String contentSelector;

  /// 內文區塊內要剔除的選擇器（標題、日期作者、廣告…）
  List<String> stripSelectors;

  /// 目錄「下一頁」選擇器
  String nextPageSelector;

  String titleSelector;
  String authorSelector;
  String introSelector;
  String coverSelector;

  /// 搜尋設定（可空 = 不支援站內搜尋）
  SourceSearchDef? search;

  /// 榜單
  List<SourceBoardDef> boards;

  /// 範例書籍網址：匯入時用來實測
  String sampleBookUrl;

  String notes;

  SourceDef({
    required this.id,
    required this.name,
    required this.hosts,
    this.extraHosts = const [],
    this.bookUrlPattern = '',
    this.chapterUrlPattern = '',
    this.bookUrlTemplate = '',
    this.tocUrlTemplate = '',
    this.chapterUrlTemplate = '',
    this.chapterListSelector = '',
    this.contentSelector = '',
    this.stripSelectors = const [],
    this.nextPageSelector = '',
    this.titleSelector = '',
    this.authorSelector = '',
    this.introSelector = '',
    this.coverSelector = '',
    this.search,
    this.boards = const [],
    this.sampleBookUrl = '',
    this.notes = '',
  });

  static List<String> _strList(Object? v) =>
      v is List ? v.map((e) => '$e').where((s) => s.trim().isNotEmpty).toList() : <String>[];

  static String _str(Object? v) => v == null ? '' : '$v';

  static SourceDef fromJson(Map<String, Object?> j) => SourceDef(
        id: _str(j['id']).trim(),
        name: _str(j['name']).trim(),
        hosts: _strList(j['hosts']).map(_normalizeHost).toList(),
        extraHosts: _strList(j['extraHosts']).map(_normalizeHost).toList(),
        bookUrlPattern: _str(j['bookUrlPattern']),
        chapterUrlPattern: _str(j['chapterUrlPattern']),
        bookUrlTemplate: _str(j['bookUrlTemplate']),
        tocUrlTemplate: _str(j['tocUrlTemplate']),
        chapterUrlTemplate: _str(j['chapterUrlTemplate']),
        chapterListSelector: _str(j['chapterListSelector']),
        contentSelector: _str(j['contentSelector']),
        stripSelectors: _strList(j['stripSelectors']),
        nextPageSelector: _str(j['nextPageSelector']),
        titleSelector: _str(j['titleSelector']),
        authorSelector: _str(j['authorSelector']),
        introSelector: _str(j['introSelector']),
        coverSelector: _str(j['coverSelector']),
        search: j['search'] is Map
            ? SourceSearchDef.fromJson(Map<String, Object?>.from(j['search'] as Map))
            : null,
        boards: j['boards'] is List
            ? (j['boards'] as List)
                .whereType<Map>()
                .map((e) => SourceBoardDef.fromJson(Map<String, Object?>.from(e)))
                .toList()
            : const [],
        sampleBookUrl: _str(j['sampleBookUrl']).trim(),
        notes: _str(j['notes']),
      );

  Map<String, Object?> toJson() => {
        'id': id,
        'name': name,
        'hosts': hosts,
        if (extraHosts.isNotEmpty) 'extraHosts': extraHosts,
        if (bookUrlPattern.isNotEmpty) 'bookUrlPattern': bookUrlPattern,
        if (chapterUrlPattern.isNotEmpty) 'chapterUrlPattern': chapterUrlPattern,
        if (bookUrlTemplate.isNotEmpty) 'bookUrlTemplate': bookUrlTemplate,
        if (tocUrlTemplate.isNotEmpty) 'tocUrlTemplate': tocUrlTemplate,
        if (chapterUrlTemplate.isNotEmpty) 'chapterUrlTemplate': chapterUrlTemplate,
        'chapterListSelector': chapterListSelector,
        'contentSelector': contentSelector,
        if (stripSelectors.isNotEmpty) 'stripSelectors': stripSelectors,
        if (nextPageSelector.isNotEmpty) 'nextPageSelector': nextPageSelector,
        if (titleSelector.isNotEmpty) 'titleSelector': titleSelector,
        if (authorSelector.isNotEmpty) 'authorSelector': authorSelector,
        if (introSelector.isNotEmpty) 'introSelector': introSelector,
        if (coverSelector.isNotEmpty) 'coverSelector': coverSelector,
        if (search != null) 'search': search!.toJson(),
        if (boards.isNotEmpty) 'boards': boards.map((b) => b.toJson()).toList(),
        if (sampleBookUrl.isNotEmpty) 'sampleBookUrl': sampleBookUrl,
        if (notes.isNotEmpty) 'notes': notes,
      };

  /// 這份定義是否可以執行（缺少關鍵欄位就不算）
  String? validate() {
    if (id.trim().isEmpty) return '缺少 id';
    if (!RegExp(r'^[A-Za-z0-9][A-Za-z0-9_-]*$').hasMatch(id)) {
      return 'id 只能用小寫英數字、-、_';
    }
    if (name.trim().isEmpty) return '缺少 name';
    if (hosts.isEmpty) return '缺少 hosts';
    if (chapterListSelector.trim().isEmpty) return '缺少 chapterListSelector';
    if (contentSelector.trim().isEmpty) return '缺少 contentSelector';
    if (bookUrlPattern.trim().isNotEmpty) {
      try {
        RegExp(bookUrlPattern);
      } catch (_) {
        return 'bookUrlPattern 不是有效的 regex';
      }
    }
    return null;
  }
}

/// 搜尋設定
class SourceSearchDef {
  /// 'get' 或 'post'
  String method;
  String url;

  /// 參數樣板，值可用 {keyword}
  Map<String, String> params;

  /// 結果頁中書籍連結的 regex（含一個 capture group = book key）
  String resultLinkPattern;

  SourceSearchDef({
    this.method = 'get',
    required this.url,
    this.params = const {},
    this.resultLinkPattern = '',
  });

  static SourceSearchDef fromJson(Map<String, Object?> j) => SourceSearchDef(
        method: ('${j['method'] ?? 'get'}').toLowerCase() == 'post' ? 'post' : 'get',
        url: '${j['url'] ?? ''}',
        params: j['params'] is Map
            ? Map<String, String>.fromEntries(
                (j['params'] as Map).entries.map((e) => MapEntry('${e.key}', '${e.value}')))
            : const {},
        resultLinkPattern: '${j['resultLinkPattern'] ?? ''}',
      );

  Map<String, Object?> toJson() => {
        'method': method,
        'url': url,
        if (params.isNotEmpty) 'params': params,
        if (resultLinkPattern.isNotEmpty) 'resultLinkPattern': resultLinkPattern,
      };
}

/// 榜單設定
class SourceBoardDef {
  String name;
  String url;
  String itemSelector;
  String linkSelector;

  SourceBoardDef({
    required this.name,
    required this.url,
    this.itemSelector = '',
    this.linkSelector = 'a',
  });

  static SourceBoardDef fromJson(Map<String, Object?> j) => SourceBoardDef(
        name: '${j['name'] ?? '榜單'}',
        url: '${j['url'] ?? ''}',
        itemSelector: '${j['itemSelector'] ?? ''}',
        linkSelector: '${j['linkSelector'] ?? 'a'}',
      );

  Map<String, Object?> toJson() => {
        'name': name,
        'url': url,
        if (itemSelector.isNotEmpty) 'itemSelector': itemSelector,
        if (linkSelector.isNotEmpty && linkSelector != 'a') 'linkSelector': linkSelector,
      };
}

String _normalizeHost(String host) =>
    host.toLowerCase().replaceFirst(RegExp(r'^www\.'), '');

/// 一份設定檔可以包含多個書源
class SourcePack {
  static const String format = 'novel-source/1';
  final List<SourceDef> sources;
  SourcePack(this.sources);

  /// 解析設定檔；格式錯誤會丟出 FormatException
  static SourcePack parse(Object? json) {
    if (json is! Map) throw const FormatException('設定檔必須是 JSON 物件');
    final fmt = '${json['format'] ?? ''}';
    if (fmt != format) {
      throw FormatException('不支援的格式「$fmt」（本版支援 $format）');
    }
    final list = json['sources'];
    if (list is! List || list.isEmpty) {
      throw const FormatException('設定檔裡沒有 sources');
    }
    final out = <SourceDef>[];
    for (final e in list) {
      if (e is! Map) continue;
      final def = SourceDef.fromJson(Map<String, Object?>.from(e));
      final err = def.validate();
      if (err != null) {
        throw FormatException('書源「${def.id.isEmpty ? '?' : def.id}」設定有誤：$err');
      }
      out.add(def);
    }
    if (out.isEmpty) throw const FormatException('設定檔裡沒有可用的書源');
    return SourcePack(out);
  }

  Object toJson() => {
        'format': format,
        'sources': sources.map((s) => s.toJson()).toList(),
      };
}
