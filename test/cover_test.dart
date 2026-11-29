import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:novel_reader/services/cover_service.dart';
import 'package:novel_reader/ui/widgets.dart';

/// 封面自動搜尋的核心規則：寧可找不到，也不要抓錯書的封面。
void main() {
  group('封面網址補全（相對 → 絕對）', () {
    test('詳情頁的相對網址補上書源主機', () {
      expect(
        resolveCoverUrl('/files/cover/12/3456.jpg', 'https://twkan.com'),
        'https://twkan.com/files/cover/12/3456.jpg',
      );
    });

    test('已經是絕對網址就原樣保留', () {
      expect(
        resolveCoverUrl('https://cdn.example.com/a.jpg', 'https://twkan.com'),
        'https://cdn.example.com/a.jpg',
      );
      expect(resolveCoverUrl('http://x.com/a.png', null), 'http://x.com/a.png');
    });

    test('協定相對（//開頭）補 https', () {
      expect(resolveCoverUrl('//cdn.example.com/a.jpg', null),
          'https://cdn.example.com/a.jpg');
    });

    test('本機封面與空值不受影響', () {
      expect(resolveCoverUrl('local:book_1_123.img', 'https://twkan.com'),
          'local:book_1_123.img');
      expect(resolveCoverUrl(null, 'https://twkan.com'), isNull);
      expect(resolveCoverUrl('  ', 'https://twkan.com'), isNull);
      expect(resolveCoverUrl('data:image/png;base64,xxx', null), isNull);
    });

    test('書源主機無效時原樣回傳（MissingSource）', () {
      expect(resolveCoverUrl('/a.jpg', 'https://'), '/a.jpg');
    });
  });

  group('生成封面顏色（同一本書永遠同色）', () {
    test('輸入相同 → 雜湊相同', () {
      expect(
        GeneratedCover.hashOf('斗破蒼穹'),
        GeneratedCover.hashOf('斗破蒼穹'),
      );
      expect(GeneratedCover.hashOf(''), GeneratedCover.hashOf(''));
    });

    test('不同書名 → 雜湊不同', () {
      expect(
        GeneratedCover.hashOf('斗破蒼穹'),
        isNot(GeneratedCover.hashOf('凡人修仙傳')),
      );
    });
  });

  group('封面書名比對', () {
    test('忽略空白、書名號與大小寫', () {
      expect(CoverService.titleMatches('《 斗破蒼穹 》', '斗破蒼穹'), isTrue);
      expect(CoverService.titleMatches('Lord of Mysteries', 'lord of mysteries'), isTrue);
    });

    test('長書名包含短書名（短的一邊至少 4 字）', () {
      expect(CoverService.titleMatches('斗破蒼穹', '斗破蒼穹之藥老傳'), isTrue);
      expect(CoverService.titleMatches('全職高手', '全職高手（番外篇）'), isTrue);
    });

    test('太短的書名只接受完全相等', () {
      expect(CoverService.titleMatches('活著', '活著真好'), isFalse);
      expect(CoverService.titleMatches('活著', '活著'), isTrue);
    });

    test('不同書名不配對', () {
      expect(CoverService.titleMatches('凡人修仙傳', '誅仙'), isFalse);
    });
  });

  group('封面作者比對', () {
    test('任一邊沒有作者就不擋', () {
      expect(CoverService.authorMatches(null, '天蠶土豆'), isTrue);
      expect(CoverService.authorMatches('天蠶土豆', null), isTrue);
    });

    test('作者不同就不採用（避免同名書抓錯封面）', () {
      expect(CoverService.authorMatches('天蠶土豆', '唐家三少'), isFalse);
    });

    test('作者相同（含空白）視為同一人', () {
      expect(CoverService.authorMatches('天蠶土豆', ' 天蠶土豆 '), isTrue);
    });
  });

  group('封面圖片檔頭檢查', () {
    test('JPEG 認得', () {
      expect(
          CoverService.looksLikeImage(
              Uint8List.fromList([0xFF, 0xD8, 0xFF, 0, 0, 0, 0, 0, 0, 0, 0, 0])),
          isTrue);
    });

    test('PNG 認得', () {
      expect(
          CoverService.looksLikeImage(Uint8List.fromList(
              [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0, 0, 0, 0])),
          isTrue);
    });

    test('GIF 認得', () {
      expect(
          CoverService.looksLikeImage(
              Uint8List.fromList(
                  [0x47, 0x49, 0x46, 0x38, 0x39, 0x61, 0, 0, 0, 0, 0, 0])),
          isTrue);
    });

    test('WEBP 認得', () {
      expect(
          CoverService.looksLikeImage(Uint8List.fromList([
            0x52, 0x49, 0x46, 0x46, // RIFF
            0, 0, 0, 0,
            0x57, 0x45, 0x42, 0x50, // WEBP
          ])),
          isTrue);
    });

    test('HTML 錯誤頁不算圖片（站方常回 200 + 錯誤頁）', () {
      final html = Uint8List.fromList('<html>404 not found</html>'.codeUnits);
      expect(CoverService.looksLikeImage(html), isFalse);
    });
  });
}
