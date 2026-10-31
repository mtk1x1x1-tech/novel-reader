import 'package:html/dom.dart';
import 'package:html/parser.dart' as html_parser;

import '../services/http_service.dart';
import '../services/web_fetcher.dart';
import 'clean.dart';

/// 自訂書源共用的抓取與解析工具（精靈與 CustomSource 都用這支）。

/// 取得頁面 HTML。
/// 先用內建瀏覽器：可正確處理 Big5／GBK 編碼與 JS 產生的目錄；
/// 瀏覽器那條路失敗才退回一般 HTTP。
Future<String> fetchAny(String url, HttpService http,
    {Duration timeout = const Duration(seconds: 30)}) async {
  // 只接受 http/https：避免使用者（或精靈）輸入 file://、javascript: 等
  // scheme 被直接載入 WebView
  final parsed = Uri.tryParse(url.trim());
  if (parsed == null ||
      (parsed.scheme != 'http' && parsed.scheme != 'https') ||
      parsed.host.isEmpty) {
    throw const FormatException('只接受 http/https 的完整網址');
  }
  String html = '';
  try {
    html = await WebFetcher.instance.fetchHtml(url, timeout: timeout);
  } catch (_) {
    // 掉到下面的 HTTP 備援
  }
  if (html.trim().isEmpty) {
    html = await http.get(url, detectCf: false);
  }
  // 自訂書源原本沒有 Cloudflare 驗證流程：遇到驗證頁會誤判成「抓不到章節」。
  // 這裡改為丟出 CfChallengeException，讓上層跳出驗證頁（通過後瀏覽器就有 cookie）。
  if (HttpService.looksLikeCfChallengePage(html)) {
    throw CfChallengeException(url);
  }
  if (HttpService.looksLikeBlockPage(html)) {
    throw FetchException('這個網站暫時阻擋了請求（Cloudflare 阻擋頁），請稍後再試');
  }
  return html;
}

/// POST 表單。先用內建瀏覽器（JS fetch：可正確解碼 GBK 並處理 Cloudflare），
/// 失敗才退回一般 HTTP。供需要表單查詢的網站（例如 69書吧搜尋）使用。
Future<String> fetchAnyPost(
    String url, Map<String, String> form, HttpService http,
    {Duration timeout = const Duration(seconds: 30)}) async {
  final parsed = Uri.tryParse(url.trim());
  if (parsed == null ||
      (parsed.scheme != 'http' && parsed.scheme != 'https') ||
      parsed.host.isEmpty) {
    throw const FormatException('只接受 http/https 的完整網址');
  }
  String html = '';
  try {
    html = await WebFetcher.instance.postForm(url, form, timeout: timeout);
  } catch (_) {
    // 掉到下面的 HTTP 備援
  }
  if (html.trim().isEmpty) {
    html = await http.postForm(url, form, detectCf: false);
  }
  if (HttpService.looksLikeCfChallengePage(html)) {
    throw CfChallengeException(url);
  }
  if (HttpService.looksLikeBlockPage(html)) {
    throw FetchException('這個網站暫時阻擋了請求（Cloudflare 阻擋頁），請稍後再試');
  }
  return html;
}

/// 取父元素（package:html 的 parent 可能是 Node）
Element? parentElement(Element e) {
  final p = e.parent;
  return p is Element ? p : null;
}

/// 網域正規化：小寫、去掉開頭的 www.
String normalizeHost(String host) =>
    host.toLowerCase().replaceFirst(RegExp(r'^www\.'), '');

/// 網址的網域是否屬於這個自訂書源（strict：正好相等或子網域）
bool hostMatches(Uri uri, String ruleHost) {
  final h = normalizeHost(uri.host);
  final r = normalizeHost(ruleHost);
  if (r.isEmpty) return false;
  return h == r || h.endsWith('.$r');
}

/// 相對網址轉絕對網址；只接受 http/https
String? absoluteUrl(String base, String href) {
  final b = Uri.tryParse(base);
  final u = Uri.tryParse(href.trim());
  if (u == null) return null;
  final abs = u.isAbsolute ? u : b?.resolveUri(u);
  if (abs == null) return null;
  if (abs.scheme != 'http' && abs.scheme != 'https') return null;
  return abs.replace(fragment: '').toString();
}

class ChapterLink {
  final String url;
  final String title;
  ChapterLink(this.url, this.title);
}

/// 依選擇器取出「連結元素」。
/// 選擇器可能選到 <a>（正常情況），也可能選到「容器」——例如自動偵測回傳的
/// `ul.chapter` 或使用者手動填的 `#chapter-list`；此時展開成容器內的所有 <a>。
List<Element> linkElements(Document doc, String selector) {
  final sel = selector.trim();
  if (sel.isEmpty) return const [];
  List<Element> els;
  try {
    els = doc.querySelectorAll(sel);
  } catch (_) {
    return const []; // 選擇器語法錯誤
  }
  final out = <Element>[];
  for (final e in els) {
    if (e.localName?.toLowerCase() == 'a') {
      out.add(e);
    } else {
      out.addAll(e.querySelectorAll('a'));
    }
  }
  return out;
}

/// 依選擇器抓出章節連結。
///
/// [allowHost] 為安全性檢查：只有通過的網域才會被接受。
/// 從遠端 HTML 取得的連結**不可**預設信任 —— 惡意頁面可以塞內網或第三方位址，
/// 讓 App 代為發送請求。
List<ChapterLink> collectChapterLinks(
    Document doc, String selector, String baseUrl,
    {bool Function(Uri uri)? allowHost}) {
  final out = <ChapterLink>[];
  final els = linkElements(doc, selector);
  final seen = <String>{};
  for (final a in els) {
    final href = (a.attributes['href'] ?? '').trim();
    if (href.isEmpty ||
        href.startsWith('#') ||
        href.toLowerCase().startsWith('javascript')) {
      continue;
    }
    final title = a.text.trim();
    if (title.isEmpty || title.length > 60) continue;
    final abs = absoluteUrl(baseUrl, href);
    if (abs == null || abs == baseUrl) continue;
    if (allowHost != null) {
      final u = Uri.tryParse(abs);
      if (u == null || !allowHost(u)) continue;
    }
    if (!seen.add(abs)) continue;
    out.add(ChapterLink(abs, title));
  }
  return out;
}

/// 列出頁面上「不符合允許網域」的章節連結網域（給精靈提示使用者用）
List<String> offHostChapterHosts(
    Document doc, String selector, String baseUrl,
    {required bool Function(Uri uri) allowHost}) {
  final hosts = <String>{};
  final els = linkElements(doc, selector);
  for (final a in els) {
    final href = (a.attributes['href'] ?? '').trim();
    if (href.isEmpty || href.startsWith('#')) continue;
    final abs = absoluteUrl(baseUrl, href);
    if (abs == null) continue;
    final u = Uri.tryParse(abs);
    if (u == null || allowHost(u)) continue;
    if (u.host.isNotEmpty) hosts.add(u.host.toLowerCase());
  }
  final list = hosts.toList()..sort();
  return list;
}

/// 內文容器的 innerHtml（找不到選擇器就退回 `body`）
String? contentHtml(Document doc, String selector) {
  Element? el;
  if (selector.trim().isNotEmpty) {
    try {
      el = doc.querySelector(selector.trim());
    } catch (_) {
      el = null;
    }
  }
  el ??= doc.body;
  return el?.innerHtml;
}

/// 在頁面上找「目錄／章節列表」連結。
/// 很多網站的書本頁只放最新章節，完整目錄在另一頁（例如 xsw 的 page-1.html）。
String? findTocUrl(Document doc, String baseUrl) {
  final hrefPat = RegExp(
      r'(page-1\.html|/list|/index|/catalog|/chapterlist|/chapters?|/all\.html|/dir)',
      caseSensitive: false);
  final textPat = RegExp('目錄|章節|章节|目录|全部章|章節列表');
  String? byText;
  String? byHref;
  for (final a in doc.querySelectorAll('a')) {
    final href = (a.attributes['href'] ?? '').trim();
    if (href.isEmpty ||
        href.startsWith('#') ||
        href.toLowerCase().startsWith('javascript')) {
      continue;
    }
    final abs = absoluteUrl(baseUrl, href);
    if (abs == null || abs == baseUrl) continue;
    final t = a.text.trim();
    if (byText == null && t.length <= 20 && textPat.hasMatch(t)) byText = abs;
    if (byHref == null && hrefPat.hasMatch(href)) byHref = abs;
  }
  return byText ?? byHref;
}

/// 內文預覽（給精靈確認用）：實際走一次清洗流程，前幾段
String previewContent(Document doc, String selector, {int max = 220}) {
  final html = contentHtml(doc, selector) ?? '';
  final paragraphs = cleanParagraphs(html);
  final s = paragraphs.take(3).join('\n');
  if (s.isEmpty) return '';
  return s.length > max ? '${s.substring(0, max)}…' : s;
}

/// 目錄若是由新到舊排列，自動翻正（用「第N章」的數字判斷）
List<ChapterLink> fixChapterOrder(List<ChapterLink> links) {
  if (links.length < 3) return links;
  int? numOf(String s) =>
      int.tryParse(RegExp(r'第\s*(\d+)\s*[章回節节]').firstMatch(s)?.group(1) ?? '') ??
      int.tryParse(RegExp(r'(\d+)').firstMatch(s)?.group(1) ?? '');
  final first = numOf(links.first.title);
  final last = numOf(links.last.title);
  if (first != null && last != null && first > last) {
    return links.reversed.toList();
  }
  return links;
}

/// 書名
String guessTitle(Document doc) {
  final og = doc
      .querySelector('meta[property="og:novel:book_name"]')
      ?.attributes['content']
      ?.trim();
  if (og != null && og.isNotEmpty) return og;
  final h = doc.querySelector('h1')?.text.trim();
  if (h != null && h.isNotEmpty && h.length <= 80) return h;
  final t = doc.querySelector('title')?.text.trim() ?? '';
  if (t.isEmpty) return '(未命名)';
  return t.split(RegExp(r'[_\-|｜（(]')).first.trim();
}

/// 作者
String? guessAuthor(Document doc) {
  final meta = doc
      .querySelector('meta[property="og:novel:author"]')
      ?.attributes['content']
      ?.trim();
  if (meta != null && meta.isNotEmpty) return meta;
  final body = doc.body?.text ?? '';
  final m = RegExp(r'作\s*者[：:]\s*([^\s|、，,;；]{1,20})').firstMatch(body);
  return m?.group(1)?.trim();
}

/// 簡介
String? guessIntro(Document doc) {
  for (final sel in [
    'meta[property="og:novel:book_intro"]',
    'meta[property="og:description"]',
    'meta[name="description"]',
  ]) {
    final v = doc.querySelector(sel)?.attributes['content']?.trim();
    if (v != null && v.length > 10) return v;
  }
  return null;
}

/// 封面
String? guessCover(Document doc, String baseUrl) {
  final og = doc
      .querySelector('meta[property="og:image"]')
      ?.attributes['content']
      ?.trim();
  if (og != null && og.isNotEmpty) {
    final abs = absoluteUrl(baseUrl, og);
    if (abs != null) return abs;
  }
  for (final img in doc.querySelectorAll('img')) {
    final src = (img.attributes['src'] ?? '').trim();
    if (src.isEmpty) continue;
    final abs = absoluteUrl(baseUrl, src);
    if (abs == null) continue;
    if (RegExp(r'(cover|book|img|pic)', caseSensitive: false).hasMatch(src)) {
      return abs;
    }
  }
  return null;
}

// ===================== 自動偵測 =====================

/// 自動找「章節列表」容器 → 回傳穩定選擇器
///
/// 做法：收集所有「看起來像章節連結」的 <a>，
/// 再從每個連結往上找「包含絕大多數候選連結、且最小的容器」。
String? guessLinkSelector(Document doc) {
  final candidates = <Element>[];
  for (final a in doc.querySelectorAll('a')) {
    final href = (a.attributes['href'] ?? '').trim();
    if (href.isEmpty ||
        href.startsWith('#') ||
        href.toLowerCase().startsWith('javascript')) {
      continue;
    }
    final t = a.text.trim();
    if (t.isEmpty || t.length > 40) continue;
    candidates.add(a);
  }
  if (candidates.length < 8) return null;

  final counts = <Element, int>{};
  for (final a in candidates) {
    var p = parentElement(a);
    var guard = 0;
    while (p != null && guard++ < 20) {
      counts[p] = (counts[p] ?? 0) + 1;
      p = parentElement(p);
    }
  }
  int countOf(Element e) => counts[e] ?? 0;

  // 以「最近的群組容器」為單位：章節列表通常是 <ul>/<div> 內一群同結構的 <a>。
  // （舊版要求單一容器涵蓋全頁 85% 的連結，遇到導覽連結多的頁面會誤選 body）
  final groupOf = <Element, int>{};
  for (final a in candidates) {
    var p = parentElement(a);
    var guard = 0;
    Element? group;
    while (p != null && guard++ < 6) {
      if (countOf(p) >= 2) {
        group = p;
        break;
      }
      p = parentElement(p);
    }
    group ??= parentElement(a);
    if (group != null) groupOf[group] = (groupOf[group] ?? 0) + 1;
  }

  Element? best;
  var bestCount = 0;
  var bestSize = 1 << 30;
  for (final entry in groupOf.entries) {
    final n = entry.value;
    final size = entry.key.querySelectorAll('*').length;
    if (n > bestCount || (n == bestCount && size < bestSize)) {
      bestCount = n;
      bestSize = size;
      best = entry.key;
    }
  }
  if (best == null || bestCount < 8) return null;

  // 往上擴張到「成員數不變」的最大容器（把 <li> 群組擴成整個 <ul>/<div>）
  var chosen = best;
  var cur = parentElement(chosen);
  var guard = 0;
  while (cur != null && guard++ < 8) {
    if (countOf(cur) != bestCount) break;
    chosen = cur;
    cur = parentElement(cur);
  }

  final name = chosen.localName?.toLowerCase();
  if (name == 'body' || name == 'html') return null; // 選到整頁 = 失敗
  // 回傳「連結」選擇器（容器 + a），語意清楚也方便使用者自己改
  return '${stableSelector(chosen, doc)} a';
}

/// 自動找「內文」容器 → 回傳穩定選擇器
String? guessContentSelector(Document doc) {
  bool inside(Element ancestor, Element node) {
    var p = parentElement(node);
    var guard = 0;
    while (p != null && guard++ < 64) {
      if (identical(p, ancestor)) return true;
      p = parentElement(p);
    }
    return false;
  }

  int linkLenOf(Element el) {
    var n = 0;
    for (final a in el.querySelectorAll('a')) {
      n += a.text.length;
    }
    return n;
  }

  // 候選：文字夠多、且不是以連結為主（排除導覽／目錄）
  final cands = <Element>[];
  final textLen = <Element, int>{};
  for (final el in doc.querySelectorAll('div,article,section,td')) {
    final len = el.text.length;
    if (len < 200) continue;
    if (linkLenOf(el) / len > 0.3) continue;
    cands.add(el);
    textLen[el] = len;
  }
  if (cands.isEmpty) return null;

  // 只留「最內層」：若某子孫候選已包含 >=90% 的文字，這層就只是外框
  // （外框常多含麵包屑、字體大小工具列等雜訊）
  final kept = <Element>[];
  for (final el in cands) {
    final len = textLen[el]!;
    var isOuter = false;
    for (final other in cands) {
      if (identical(other, el)) continue;
      if (textLen[other]! >= len * 0.9 && inside(el, other)) {
        isOuter = true;
        break;
      }
    }
    if (!isOuter) kept.add(el);
  }

  final pool = kept.isEmpty ? cands : kept;
  Element? best;
  var bestLen = 0;
  for (final el in pool) {
    final len = textLen[el]!;
    if (len > bestLen) {
      bestLen = len;
      best = el;
    }
  }
  final chosen = best;
  if (chosen == null) return null;
  final name = chosen.localName?.toLowerCase();
  if (name == 'body' || name == 'html') return null;
  return stableSelector(chosen, doc);
}

final _identRe = RegExp(r'^[A-Za-z][A-Za-z0-9_-]*$');

/// 為元素產生「在這份文件裡唯一」的 CSS 選擇器
String stableSelector(Element el, Document doc) {
  final id = el.id;
  int count(String sel) {
    try {
      return doc.querySelectorAll(sel).length;
    } catch (_) {
      return -1;
    }
  }

  if (_identRe.hasMatch(id) && count('#$id') == 1) return '#$id';

  final cls = el.classes.where(_identRe.hasMatch).take(2).toList();
  final simple = (el.localName ?? '') + cls.map((c) => '.$c').join();
  if (count(simple) == 1) return simple;

  // 往上拼路徑（最多 6 層）
  final parts = <String>[simple];
  var cur = parentElement(el);
  var depth = 0;
  while (cur != null && depth < 6) {
    parts.insert(0, _simpleWithIndex(cur));
    final path = parts.join(' > ');
    if (count(path) == 1) return path;
    cur = parentElement(cur);
    depth++;
  }
  return simple; // 盡力而為
}

String _simpleWithIndex(Element e) {
  final id = e.id;
  if (_identRe.hasMatch(id)) return '#$id';
  final cls = e.classes.where(_identRe.hasMatch).take(2).map((c) => '.$c').join();
  final same = <Element>[];
  final parent = parentElement(e);
  if (parent != null) {
    for (final c in parent.children) {
      if (c.localName == e.localName) same.add(c);
    }
  }
  final idx = same.isEmpty ? 1 : same.indexOf(e) + 1;
  return '${e.localName}$cls:nth-of-type($idx)';
}

Document parseHtml(String html) => html_parser.parse(html);
