import 'package:flutter_test/flutter_test.dart';
import 'package:novel_reader/sources/hant.dart';

void main() {
  test('簡→繁＋台灣詞彙：詞彙級對照（軟件→軟體、鼠標→滑鼠、內存→記憶體）', () {
    expect(Hant.toTraditional('软件'), '軟體');
    expect(Hant.toTraditional('鼠标'), '滑鼠');
    expect(Hant.toTraditional('内存'), '記憶體');
    expect(Hant.toTraditional('这个软件很好用'), '這個軟體很好用');
  });

  test('簡→繁：整句轉換與標點不變', () {
    expect(
      Hant.toTraditional('我们现在开始学习，这本书很好看！'),
      '我們現在開始學習，這本書很好看！',
    );
  });

  test('maybeToTraditional：繁體原文（含「后、里、呢」）不亂轉；簡體才轉且不重複轉', () {
    expect(Hant.maybeToTraditional('皇后說：這是最好的時代，你呢？'), '皇后說：這是最好的時代，你呢？');
    expect(Hant.maybeToTraditional('他走了三公里，心裏卻很平靜。'), '他走了三公里，心裏卻很平靜。');
    expect(Hant.maybeToTraditional('这个软件'), '這個軟體');
    expect(Hant.maybeToTraditional('這個軟體'), '這個軟體');
    expect(Hant.maybeToTraditional(''), '');
  });
}
