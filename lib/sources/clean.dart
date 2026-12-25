import 'package:html/parser.dart' as html_parser;

/// 內文清潔：把章節內的 HTML 轉成乾淨的段落列表
/// （去除廣告、浮水印、報錯連結、簡體站水印行等）
///
/// [extraJunk]：書源專屬的水印字串（例如某站的「站名＋網域」），
/// 只對這次清洗生效；通用浮水印詞彙留在 [_junkKeywords]。
List<String> cleanParagraphs(String innerHtml, {List<String> extraJunk = const []}) {
  var s = innerHtml
      .replaceAll(RegExp(r'<script[\s\S]*?</script>', caseSensitive: false), '')
      .replaceAll(RegExp(r'<style[\s\S]*?</style>', caseSensitive: false), '');

  // 分段：<br>、</p>、</div>（常見三種）
  final parts = s.split(RegExp(r'<br\s*/?\s*>|</p>|</div>', caseSensitive: false));
  final out = <String>[];
  for (final part in parts) {
    if (part.trim().isEmpty) continue;
    // 剝掉殘餘標籤 + 解碼 HTML 實體
    var text = html_parser.parseFragment(part).text ?? '';
    text = text
        .replaceAll('\u00A0', ' ')
        .replaceAll('\u3000', ' ')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
    if (_isJunk(text, extraJunk)) continue;
    out.add(text);
  }
  return out;
}

String _normalize(String s) => s.replaceAll(RegExp(r'\s+'), '');

/// 若第一段就是章節標題（網站常見重複），移除它
void dropTitleParagraph(List<String> paragraphs, String title) {
  if (paragraphs.isEmpty || title.isEmpty) return;
  final t0 = _normalize(paragraphs.first);
  final tt = _normalize(title);
  if (t0.isEmpty) return;
  if (t0 == tt || (tt.length > 4 && t0.length > 4 && (tt.contains(t0) || t0.contains(tt)))) {
    paragraphs.removeAt(0);
  }
}

/// 通用浮水印／廣告詞彙（各站常見）。
/// 站方專屬字串（某站的「站名＋網域」）不放這裡，由該書源經
/// [cleanParagraphs] 的 extraJunk 參數傳入。
const _junkKeywords = [
  '全網首發',
  '請記住',
  '觀看最快的章節更新',
  '報告錯誤',
  '最快更新',
  '記住網址',
  '章節錯誤',
  '最新章節盡在',
  '請收藏本站',
  '加入書籤',
];

bool _isJunk(String text, List<String> extraJunk) {
  if (text.isEmpty) return true;
  final trimmed = text.replaceAll(RegExp(r'[\s()（）]+'), '');
  if (trimmed == '本章完' || trimmed == '完') return true;
  for (final k in _junkKeywords) {
    if (text.contains(k)) return true;
  }
  for (final k in extraJunk) {
    if (text.contains(k)) return true;
  }
  return _hasFancyRunes(text);
}

/// 偵測「花俏 Unicode 字元」（站名浮水印用數學字母區段，如 𝕥𝕨𝕜𝕒𝕟）
bool _hasFancyRunes(String text) {
  for (final r in text.runes) {
    if ((r >= 0x1D400 && r <= 0x1D7FF) || // Mathematical Alphanumeric Symbols
        (r >= 0x1F100 && r <= 0x1F1FF) || // Enclosed Alphanumeric Supplement
        (r >= 0x1F600 && r <= 0x1F64F)) {
      // Emoticons
      return true;
    }
  }
  return false;
}
