import 'opencc_data.dart';

/// 離線簡→繁（台灣用語）轉換器。
///
/// 字典來自 OpenCC（Apache-2.0，https://github.com/BYVoid/OpenCC）：
/// 1. 簡體 → 繁體：STPhrases（詞組最長匹配）＋ STCharacters（單字對照）
/// 2. 繁體 → 台灣用語：TWPhrases（例：軟件→軟體、鼠標→滑鼠、內存→記憶體）
///    ＋ TWVariants（例：僞→偽、啓→啟）
///
/// 字典內嵌在 [opencc_data.dart]（程式碼常數），首次使用時才解析，
/// 完全離線、同步呼叫（不需 await、不依賴 asset bundle）。
class Hant {
  Hant._();

  static Map<String, String>? _stPhrases;
  static Map<String, String>? _stChars;
  static Map<String, String>? _twPhrases;
  static Map<String, String>? _twChars;
  static int _maxStLen = 1;
  static int _maxTwLen = 1;

  static Map<String, String> _parse(String data) {
    final m = <String, String>{};
    for (final raw in data.split('\n')) {
      final line = raw.trim();
      if (line.isEmpty) continue;
      final t = line.indexOf('\t');
      if (t <= 0) continue;
      m[line.substring(0, t)] = line.substring(t + 1);
    }
    return m;
  }

  static int _longestKey(Map<String, String> m) {
    var max = 1;
    for (final k in m.keys) {
      if (k.length > max) max = k.length;
    }
    return max;
  }

  static void _ensure() {
    if (_stPhrases != null) return;
    _stPhrases = _parse(kStPhrasesData);
    _stChars = _parse(kStCharsData);
    _twPhrases = _parse(kTwPhrasesData);
    _twChars = _parse(kTwVariantsData);
    _maxStLen = _longestKey(_stPhrases!);
    _maxTwLen = _longestKey(_twPhrases!);
  }

  /// 一輪掃描：先試最長詞組（最多 [maxLen] 字，>= 2 字），
  /// 沒中再查單字對照表 [chars]；兩者都沒有就原樣輸出。
  static String _convert(
    String input,
    Map<String, String> phrases,
    int maxLen,
    Map<String, String> chars,
  ) {
    final out = StringBuffer();
    final n = input.length;
    var i = 0;
    while (i < n) {
      var matched = false;
      final remain = n - i;
      final maxTry = remain < maxLen ? remain : maxLen;
      for (var len = maxTry; len >= 2; len--) {
        final v = phrases[input.substring(i, i + len)];
        if (v != null) {
          out.write(v);
          i += len;
          matched = true;
          break;
        }
      }
      if (matched) continue;
      final unit = input[i];
      out.write(chars[unit] ?? unit);
      i++;
    }
    return out.toString();
  }

  /// 簡體（含大陸用語）→ 繁體台灣用語。對已是繁體的輸入不保證無害（例：后→後），
  /// 只用在確定是簡體的內容（69書吧）；一般文字請用 [maybeToTraditional]。
  static String toTraditional(String input) {
    if (input.isEmpty) return input;
    _ensure();
    final st = _convert(input, _stPhrases!, _maxStLen, _stChars!);
    return _convert(st, _twPhrases!, _maxTwLen, _twChars!);
  }

  /// 明確只出現在簡體的高頻字（繁體文本不會出現）。
  /// 用來判斷「這段是不是簡體」；傳統來源（twkan／xsw／zhswx）與已轉換過的內容都不會誤判。
  static const Set<String> _simplifiedHints = {
    '这', '个', '说', '时', '间', '们', '来', '对', '还', '现', '发', '关', '门',
    '见', '长', '开', '头', '书', '画', '样', '经', '过', '进', '动', '问', '题',
    '为', '与', '从', '会', '东', '车', '马', '鸟', '鱼', '龙', '风', '飞', '华',
    '国', '语', '读', '写', '听', '爱', '梦', '记', '认', '识', '让', '讲', '谈',
    '话', '请', '谢', '欢', '迎', '边', '远', '运', '达', '选', '适', '连', '迟',
    '递', '邮', '钟', '铁', '银', '钱', '错', '镜', '阳', '阴', '阵', '队', '险',
    '难', '颜', '预', '领', '频', '额', '饭', '饮', '馆', '骑', '驾', '验', '机',
    '场', '战', '争', '变', '点', '线', '级', '给', '结', '红', '绿', '蓝', '谁',
    '吗', '虽', '将', '当', '应', '该',
  };

  /// 這是繁體原文中常見、不能被誤判成簡體的字（保留說明用；不在 hints 內）
  // 里、沒、呢、怎、然、迎、卻、無、后、干、台、只、面、系、制、松、須、準、斗、復、劃、幾、葉、籲、嚇、於

  /// 看起來像簡體才轉換；已是繁體（或正常繁體文章）原樣回傳。
  static String maybeToTraditional(String input) {
    if (input.isEmpty) return input;
    for (var i = 0; i < input.length; i++) {
      if (_simplifiedHints.contains(input[i])) {
        return toTraditional(input);
      }
    }
    return input;
  }
}
