import 'package:flutter_test/flutter_test.dart';
import 'package:novel_reader/models/sync_payload.dart';

void main() {
  test('SyncBook 書單／標籤可進出 toRow/fromRow', () {
    final b = SyncBook(
      sourceId: 'shuba',
      bookKey: '90175',
      title: 'T',
      folder: '科幻',
      tags: '["x","y"]',
    );
    final row = b.toRow();
    expect(row['folder'], '科幻');
    expect(row['tags'], '["x","y"]');
    final back = SyncBook.fromRow(Map<String, Object?>.from(row));
    expect(back.folder, '科幻');
    expect(back.tags, '["x","y"]');
  });

  test('沒有書單／標籤時序列化為 null（舊資料相容）', () {
    final row = SyncBook(sourceId: 'a', bookKey: 'b', title: 'T').toRow();
    expect(row['folder'], isNull);
    expect(row['tags'], isNull);
  });

  test('合併：書單／標籤較新者沒有時沿用另一台（資料保留優先）', () {
    final newer = SyncBook(
        sourceId: 'a', bookKey: 'b', title: 'T', updatedAt: 200);
    final older = SyncBook(
        sourceId: 'a',
        bookKey: 'b',
        title: 'T',
        updatedAt: 100,
        folder: '我的最愛',
        tags: '["追更"]');
    final m = SyncPayload.merge(
      SyncPayload(deviceId: 'a', deviceName: 'a', exportedAt: 200, books: [newer]),
      SyncPayload(deviceId: 'b', deviceName: 'b', exportedAt: 100, books: [older]),
    );
    expect(m.books.single.folder, '我的最愛');
    expect(m.books.single.tags, '["追更"]');
  });
}
