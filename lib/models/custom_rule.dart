/// 自訂書源規則（使用者自己加入的小說網站）
class CustomRule {
  String id;
  String name;

  /// 正規化網域（小寫、不含開頭 www.），例如 example.com
  String host;

  /// 範例書籍頁網址（貼進來的那個）
  String bookUrl;

  /// 章節連結的 CSS 選擇器，例如 `#list a`
  String linkSel;

  /// 內文的 CSS 選擇器，例如 `#content`
  String contentSel;

  /// 目錄「下一頁」連結的 CSS 選擇器（可空）
  String nextSel;

  /// 額外允許的網域（例如章節放在另一個 CDN 網域）。
  /// 需由使用者在精靈中明確確認，預設為空 → 只接受 [host] 及其子網域。
  List<String> extraHosts;

  /// 目錄頁樣本（若目錄與書本頁不同才會填）
  String tocUrlSample;

  /// 目錄網址樣板（含 `{key}`）。例如 `https://site.com/book/{key}/`
  /// 讓「同一網站的其他書」也能找到自己的目錄頁。
  String tocTemplate;

  /// 從網址路徑取出書 key 的 regex（由精靈自動產生，含一個 capture group）
  String idRegex;

  CustomRule({
    required this.id,
    required this.name,
    required this.host,
    required this.bookUrl,
    required this.linkSel,
    required this.contentSel,
    this.nextSel = '',
    List<String>? extraHosts,
    this.tocUrlSample = '',
    this.tocTemplate = '',
    this.idRegex = '',
  }) : extraHosts = extraHosts ?? <String>[];

  Map<String, Object?> toJson() => {
        'id': id,
        'name': name,
        'host': host,
        'bookUrl': bookUrl,
        'linkSel': linkSel,
        'contentSel': contentSel,
        'nextSel': nextSel,
        'extraHosts': extraHosts,
        'tocUrlSample': tocUrlSample,
        'tocTemplate': tocTemplate,
        'idRegex': idRegex,
      };

  static CustomRule fromJson(Map<String, Object?> j) => CustomRule(
        id: '${j['id']}',
        name: '${j['name'] ?? '自訂書源'}',
        host: '${j['host'] ?? ''}',
        bookUrl: '${j['bookUrl'] ?? ''}',
        extraHosts: (j['extraHosts'] is List)
            ? (j['extraHosts'] as List).map((e) => '$e').toList()
            : <String>[],
        linkSel: '${j['linkSel'] ?? ''}',
        contentSel: '${j['contentSel'] ?? ''}',
        nextSel: '${j['nextSel'] ?? ''}',
        tocUrlSample: '${j['tocUrlSample'] ?? ''}',
        tocTemplate: '${j['tocTemplate'] ?? ''}',
        idRegex: '${j['idRegex'] ?? ''}',
      );

  CustomRule copyWith({
    String? name,
    String? host,
    String? bookUrl,
    String? linkSel,
    String? contentSel,
    String? nextSel,
    List<String>? extraHosts,
    String? tocUrlSample,
    String? tocTemplate,
    String? idRegex,
  }) =>
      CustomRule(
        id: id,
        name: name ?? this.name,
        host: host ?? this.host,
        bookUrl: bookUrl ?? this.bookUrl,
        linkSel: linkSel ?? this.linkSel,
        contentSel: contentSel ?? this.contentSel,
        nextSel: nextSel ?? this.nextSel,
        extraHosts: extraHosts ?? this.extraHosts,
        tocUrlSample: tocUrlSample ?? this.tocUrlSample,
        tocTemplate: tocTemplate ?? this.tocTemplate,
        idRegex: idRegex ?? this.idRegex,
      );
}
