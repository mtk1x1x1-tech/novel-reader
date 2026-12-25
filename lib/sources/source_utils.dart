import 'package:html/dom.dart' as dom;

import '../models/models.dart';
import '../services/http_service.dart';
import 'clean.dart';

/// 內建書源與宣告式引擎共用的「解析端」工具。
///
/// （抓取端的 fetchAny／hostMatches／absoluteUrl 在 [custom_parse.dart]；
/// 這裡只放多個書源實作共用、且不依赖抓取路徑的東西。）

/// 相對網址 → 絕對網址。
///
/// 保留各書源原本的串接語意（`'$base$href'`，href 幾乎都以 `/` 開頭）；
/// 已經是 http(s) 絕對網址就原樣回傳。
String resolveHref(String base, String href) =>
    href.startsWith('http') ? href : '$base$href';

/// 章節內文收尾：取容器 → 剔廣告 → 清洗 → 去重標題 → 空檢查。
///
/// 原本 twkan／xsw／zhswx／shuba／declarative 五個實作各手寫一份尾巴。
///
/// - [container]：內文容器元素（有 [stripSelectors] 時先從它上面剔除）
/// - [rawHtml]：內文由多個區塊組合而成時（例如 xsw 的 #nr1..#nrN），
///   直接傳組好的 HTML；此時 [container] 給 null
/// - [missingMessage]：container 與 rawHtml 都為 null 時，用它擲 [FetchException]
/// - [emptyMessage]：清洗後段落為空時，用它擲 [FetchException]；null = 不檢查
/// - [titleFallback]：[title] 為空時改用的標題
/// - [extraJunk]：書源專屬的水印字串（透傳給 [cleanParagraphs]）
ChapterContent finishChapter(
  dom.Element? container, {
  required String title,
  String? rawHtml,
  String? missingMessage,
  String? emptyMessage,
  List<String> stripSelectors = const [],
  String titleFallback = '',
  List<String> extraJunk = const [],
}) {
  if (container == null && rawHtml == null) {
    if (missingMessage != null) throw FetchException(missingMessage);
  }
  if (container != null) {
    for (final sel in stripSelectors) {
      for (final n in container.querySelectorAll(sel).toList()) {
        n.remove();
      }
    }
  }
  final paragraphs =
      cleanParagraphs(rawHtml ?? container?.innerHtml ?? '', extraJunk: extraJunk);
  dropTitleParagraph(paragraphs, title);
  if (paragraphs.isEmpty && emptyMessage != null) {
    throw FetchException(emptyMessage);
  }
  return ChapterContent(
    title: title.isEmpty ? titleFallback : title,
    paragraphs: paragraphs,
  );
}
