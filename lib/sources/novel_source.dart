import '../models/models.dart';

/// 書源抽象介面：每個網站一個實作
abstract class NovelSource {
  String get id;

  /// 顯示名稱
  String get name;

  /// 此書源使用的 User-Agent
  String get userAgent;

  /// 此書源的基底網址（含 scheme，例：https://twkan.com）
  String get baseUrl;

  /// 搜尋書籍
  Future<List<SearchResultItem>> search(String keyword);

  /// 此書源提供的排行榜／書單
  List<RankingBoard> get boards;

  /// 載入某個排行榜（[page] 從 1 開始，不支援翻頁的書源自動忽略）
  Future<List<SearchResultItem>> loadBoard(RankingBoard board, {int page = 1});

  /// 書籍詳情（即時抓取）
  Future<Book> bookDetail(String bookKey);

  /// 載入章節目錄。
  /// [knownChapterCount] > 0 時（檢查更新），實作可以只抓新章節。
  Future<List<ChapterRef>> loadToc(String bookKey, {int knownChapterCount = 0});

  /// 抓取單一章節內文
  Future<ChapterContent> chapterContent(String bookKey, String chapterKey);

  /// 從網址解析出書籍 key（比對 host 與路徑）
  String? matchBookKey(Uri uri);

  /// 從網址解析出章節 key（可為 null）
  String? matchChapterKey(Uri uri);
}
