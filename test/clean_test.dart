import 'package:flutter_test/flutter_test.dart';
import 'package:novel_reader/sources/clean.dart';

void main() {
  test('清潔內文：去掉廣告、浮水印、報錯連結，保留正文', () {
    const raw = '''
      <p class="mm-content">第1章&nbsp;測試章節</p><br/>
      <br/>
      &nbsp;&nbsp;&nbsp;&nbsp;這是第一段正文。<br /><br />
      &nbsp;&nbsp;&nbsp;&nbsp;本書由𝕥𝕨𝕜𝕒𝕟.𝕔𝕠𝕞全網首發<br/>
      <br/>
      &nbsp;&nbsp;&nbsp;&nbsp;這是第二段正文。<br/><br/>
      <center><a href="javascript:baocuo(1,2);">>>報告錯誤<<</a></center>
      <div class="txtad"><script>loadAdv(10,0);</script></div>
      （本章完）
    ''';
    final out = cleanParagraphs(raw);
    expect(out, ['第1章 測試章節', '這是第一段正文。', '這是第二段正文。']);
  });

  test('移除與標題重複的首段', () {
    final ps = ['第1章 測試章節', '正文開始'];
    dropTitleParagraph(ps, '第1章　測試章節');
    expect(ps, ['正文開始']);
  });

  test('xsw 浮水印行（含花俏 Unicode 字元）會被過濾', () {
    const raw =
        '（請記住&nbsp;追台灣小說就上台灣小說網，t𝕨𝕤𝕨.𝕥𝕨輕鬆讀&nbsp;網站，觀看最快的章節更新）<br/><br/>&nbsp;&nbsp;&nbsp;&nbsp;真正的段落';
    final out = cleanParagraphs(raw);
    expect(out, ['真正的段落']);
  });

  test('站方專屬水印字串經 extraJunk 過濾（不傳則保留）', () {
    const raw = '真正的段落<br/>宙斯小說網出品<br/>zhswx.com 章節內容';
    expect(cleanParagraphs(raw), ['真正的段落', '宙斯小說網出品', 'zhswx.com 章節內容']);
    expect(cleanParagraphs(raw, extraJunk: const ['宙斯小說', 'zhswx.com']), ['真正的段落']);
  });
}
