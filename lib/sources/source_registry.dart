import '../models/models.dart';
import '../services/custom_source_store.dart';
import '../services/http_service.dart';
import '../services/settings.dart';
import '../services/source_def_store.dart';
import 'declarative_source.dart';
import 'custom_source.dart';
import 'novel_source.dart';
import 'shuba_source.dart';
import 'twkan_source.dart';
import 'xsw_source.dart';
import 'zhswx_source.dart';

/// 網址比對結果
class UrlMatch {
  final NovelSource source;
  final String bookKey;
  final String? chapterKey;
  UrlMatch({required this.source, required this.bookKey, this.chapterKey});
}

/// 自訂書源被刪除後，書架上還留著的書會用這個替代品，
/// 避免整個 App 因為 byId() 找不到而崩掉（顯示錯誤訊息即可）。
class MissingSource implements NovelSource {
  @override
  final String id;
  MissingSource(this.id);

  Never _gone() => throw FetchException('這個自訂書源已被刪除，請重新加入或改用其他書源');

  @override
  String get name => '（已刪除的書源）';
  @override
  String get userAgent => HttpService.desktopUa;
  @override
  String get baseUrl => 'https://';
  @override
  List<RankingBoard> get boards => const [];
  @override
  Future<List<SearchResultItem>> search(String keyword) async => _gone();
  @override
  Future<List<SearchResultItem>> loadBoard(RankingBoard board,
          {int page = 1}) async =>
      _gone();
  @override
  Future<Book> bookDetail(String bookKey) async => _gone();
  @override
  Future<List<ChapterRef>> loadToc(String bookKey,
          {int knownChapterCount = 0}) async =>
      _gone();
  @override
  Future<ChapterContent> chapterContent(String bookKey, String chapterKey) async =>
      _gone();
  @override
  String? matchBookKey(Uri uri) => null;
  @override
  String? matchChapterKey(Uri uri) => null;
}

/// 幫書源套上使用者自訂的顯示名稱（設定 → 進階 → 書源管理）
class RenamedSource implements NovelSource {
  final NovelSource inner;
  final String? customName;
  RenamedSource(this.inner, this.customName);

  @override
  String get id => inner.id;
  @override
  String get name =>
      (customName == null || customName!.trim().isEmpty) ? inner.name : customName!;
  @override
  String get userAgent => inner.userAgent;
  @override
  String get baseUrl => inner.baseUrl;
  @override
  List<RankingBoard> get boards => inner.boards;
  @override
  Future<List<SearchResultItem>> search(String keyword) => inner.search(keyword);
  @override
  Future<List<SearchResultItem>> loadBoard(RankingBoard board, {int page = 1}) =>
      inner.loadBoard(board, page: page);
  @override
  Future<Book> bookDetail(String bookKey) => inner.bookDetail(bookKey);
  @override
  Future<List<ChapterRef>> loadToc(String bookKey, {int knownChapterCount = 0}) =>
      inner.loadToc(bookKey, knownChapterCount: knownChapterCount);
  @override
  Future<ChapterContent> chapterContent(String bookKey, String chapterKey) =>
      inner.chapterContent(bookKey, chapterKey);
  @override
  String? matchBookKey(Uri uri) => inner.matchBookKey(uri);
  @override
  String? matchChapterKey(Uri uri) => inner.matchChapterKey(uri);
}

/// 內建書源 + 使用者自訂書源的登錄檔
class SourceRegistry {
  final HttpService _http;
  final CustomSourceStore store;
  final SourceDefStore defStore;
  final SettingsService settings;
  final Map<String, NovelSource> _builtin;

  SourceRegistry(this._http, this.store, this.defStore, this.settings)
      : _builtin = {
          'twkan': TwkanSource(_http),
          'xsw': XswSource(_http),
          'zhswx': ZhswxSource(_http),
          'shuba': ShubaSource(_http),
        };

  NovelSource _wrap(NovelSource s) =>
      RenamedSource(s, settings.sourceName(s.id));

  /// 全部內建書源（含已被使用者隱藏者，書源管理頁用）
  List<NovelSource> get builtinAll =>
      _builtin.values.map(_wrap).toList(growable: false);

  /// 可用的內建書源（探索用；已隱藏者不列）
  List<NovelSource> get builtin => _builtin.values
      .where((s) => !settings.isSourceDisabled(s.id))
      .map(_wrap)
      .toList(growable: false);

  List<NovelSource> _wrapAll(Iterable<NovelSource> list) =>
      list.map(_wrap).toList(growable: false);

  /// 已匯入的書源設定檔（資料驅動）
  List<NovelSource> get importedAll =>
      _wrapAll(defStore.defs.map((d) => DeclarativeSource(d, _http)));

  /// 可用的匯入書源（探索用）
  List<NovelSource> get imported => _wrapAll(defStore.defs
      .where((d) => !settings.isSourceDisabled('def:${d.id}'))
      .map((d) => DeclarativeSource(d, _http)));

  /// 自訂書源（每次依目前規則建立）
  List<NovelSource> get custom => _wrapAll(
      store.rules.map((r) => CustomSource(r, _http)));

  List<NovelSource> get all => [...builtin, ...imported, ...custom];

  /// 依 id 取得書源（含已隱藏者：書架上的書仍要能讀）
  NovelSource byId(String id) {
    final b = _builtin[id];
    if (b != null) return _wrap(b);
    if (id.startsWith('def:')) {
      final def = defStore.byId(id.substring('def:'.length));
      if (def != null) return _wrap(DeclarativeSource(def, _http));
    }
    if (id.startsWith('custom:')) {
      final rule = store.byId(id.substring('custom:'.length));
      if (rule != null) return _wrap(CustomSource(rule, _http));
    }
    return MissingSource(id);
  }

  bool isCustomId(String id) => id.startsWith('custom:');

  /// 目前可辨識的所有網站主機（給「貼網址」失敗時的動態提示，
  /// 不再寫死站名清單，新增書源後提示會自動跟上）
  List<String> supportedHosts() {
    final hosts = <String>{};
    for (final s in [...builtinAll, ...importedAll, ...custom]) {
      try {
        final h = Uri.parse(s.baseUrl).host;
        if (h.isNotEmpty) hosts.add(h);
      } catch (_) {}
    }
    final list = hosts.toList()..sort();
    return list;
  }

  /// 從任意網址判斷書源與書籍（支援 www / m / book / txt 各種路徑）
  UrlMatch? matchUrl(String input) {
    input = input.trim();
    if (!input.startsWith('http')) input = 'https://$input';
    Uri uri;
    try {
      uri = Uri.parse(input);
    } catch (_) {
      return null;
    }
    // 內建優先
    for (final src in _builtin.values) {
      final bookKey = src.matchBookKey(uri);
      if (bookKey != null) {
        return UrlMatch(
          source: src,
          bookKey: bookKey,
          chapterKey: src.matchChapterKey(uri),
        );
      }
    }
    // 已匯入的書源設定檔
    for (final src in [...importedAll, ...custom]) {
      final bookKey = src.matchBookKey(uri);
      if (bookKey != null) {
        return UrlMatch(
          source: src,
          bookKey: bookKey,
          chapterKey: src.matchChapterKey(uri),
        );
      }
    }
    return null;
  }
}
