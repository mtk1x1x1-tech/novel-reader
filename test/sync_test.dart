import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:novel_reader/models/sync_payload.dart';
import 'package:novel_reader/services/sync_crypto.dart';

SyncBook book({
  String title = 'A',
  int updatedAt = 1000,
  int? lastReadAt,
  int lastIndex = -1,
  double lastOffset = 0,
  int? deletedAt,
  int pendingNew = 0,
}) =>
    SyncBook(
      sourceId: 'shuba',
      bookKey: '90175',
      title: title,
      updatedAt: updatedAt,
      lastReadAt: lastReadAt,
      lastChapterIndex: lastIndex,
      lastOffset: lastOffset,
      deletedAt: deletedAt,
      pendingNew: pendingNew,
    );

SyncPayload payload(List<SyncBook> books, {int at = 1000, List<SyncChapter> ch = const []}) =>
    SyncPayload(
      deviceId: 'dev',
      deviceName: 'test',
      exportedAt: at,
      books: books,
      chapters: ch,
    );

void main() {
  test('書本資訊以 updated_at 較新者為準', () {
    final a = payload([book(title: '舊書名', updatedAt: 100)], at: 100);
    final b = payload([book(title: '新書名', updatedAt: 200)], at: 200);
    final m = SyncPayload.merge(a, b);
    expect(m.books.single.title, '新書名');
  });

  test('閱讀進度聽「最近在讀」的那台', () {
    // A：資訊較新，但只在舊時間讀過；B：資訊較舊，但剛剛讀到第 50 章
    final a = payload([book(title: 'A', updatedAt: 900, lastReadAt: 100, lastIndex: 3)], at: 900);
    final b = payload([book(title: 'B', updatedAt: 500, lastReadAt: 800, lastIndex: 50, lastOffset: 0.5)], at: 500);
    final m = SyncPayload.merge(a, b);
    final r = m.books.single;
    expect(r.title, 'A');           // 書名取較新的
    expect(r.lastChapterIndex, 50); // 進度取較新的
    expect(r.lastOffset, 0.5);
    expect(r.lastReadAt, 800);
  });

  test('較新的刪除（墓碑）會勝出', () {
    final alive = book(updatedAt: 100);
    final deleted = book(updatedAt: 100, deletedAt: 900);
    final m = SyncPayload.merge(
      payload([alive], at: 100),
      payload([deleted], at: 100),
    );
    expect(m.books.single.isDeleted, isTrue);
  });

  test('舊的墓碑不會蓋掉後來的閱讀', () {
    final deletedOld = book(updatedAt: 100, deletedAt: 100);
    final readLater = book(updatedAt: 500, lastReadAt: 400, lastIndex: 7);
    final m = SyncPayload.merge(
      payload([deletedOld], at: 100),
      payload([readLater], at: 500),
    );
    expect(m.books.single.isDeleted, isFalse);
  });

  test('章節清單取聯集', () {
    final a = payload([book()], ch: [
      SyncChapter(sourceId: 'shuba', bookKey: '90175', chapterKey: '1', idx: 0),
    ]);
    final b = payload([book()], ch: [
      SyncChapter(sourceId: 'shuba', bookKey: '90175', chapterKey: '2', idx: 1),
    ]);
    final m = SyncPayload.merge(a, b);
    expect(m.chapters.length, 2);
  });

  test('書源隱藏清單取聯集（兩邊都隱藏才會隱藏，較安全）', () {
    final a = SyncPayload(
      deviceId: 'a', deviceName: 'a', exportedAt: 100,
      sources: const SyncSources(disabled: ['zhswx']),
    );
    final b = SyncPayload(
      deviceId: 'b', deviceName: 'b', exportedAt: 200,
      sources: const SyncSources(disabled: []),
    );
    expect(SyncPayload.merge(a, b).sources.disabled, ['zhswx']);
  });

  test('同步檔可加密後解密還原', () async {
    final src = payload([book(title: '機密書名', lastIndex: 12, lastReadAt: 5)]);
    final plain = utf8.encode(jsonEncode(src.toJson()));
    final enc = await SyncCrypto.encryptBytes(plain, 'pw123');
    expect(String.fromCharCodes(enc).contains('機密書名'), isFalse); // 內容不可見
    final dec = await SyncCrypto.decryptBytes(enc, 'pw123');
    final back = SyncPayload.fromJson(
        Map<String, Object?>.from(jsonDecode(utf8.decode(dec)) as Map));
    expect(back.books.single.title, '機密書名');
    expect(back.books.single.lastChapterIndex, 12);
  });

  test('密碼錯誤會失敗', () async {
    final enc = await SyncCrypto.encryptBytes(utf8.encode('[]'), 'right');
    expect(() => SyncCrypto.decryptBytes(enc, 'wrong'), throwsFormatException);
  });

  test('格式不符會拒絕', () {
    expect(
      () => SyncPayload.fromJson({'format': 'something-else'}),
      throwsFormatException,
    );
  });
}
