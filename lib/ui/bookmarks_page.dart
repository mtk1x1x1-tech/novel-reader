import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../models/models.dart';
import '../services/db.dart';
import '../services/library_service.dart';
import 'reader_page.dart';

/// 全部書籤總覽：書名＋章節＋段落預覽；點擊跳到該章該段，可刪除
class BookmarksPage extends StatefulWidget {
  const BookmarksPage({super.key});

  @override
  State<BookmarksPage> createState() => _BookmarksPageState();
}

class _BookmarksPageState extends State<BookmarksPage> {
  List<BookmarkWithBook> _items = [];
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final db = context.read<AppDatabase>();
    final items = await db.allBookmarks();
    if (!mounted) return;
    setState(() {
      _items = items;
      _loading = false;
    });
  }

  Future<void> _open(BookmarkWithBook e) async {
    final library = context.read<LibraryService>();
    final chapters = await library.chaptersOf(e.book);
    if (!mounted) return;
    if (chapters.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('這本書的目錄還沒載入，請先到書本頁檢查更新')));
      return;
    }
    final idx = e.bookmark.chapterIndex.clamp(0, chapters.length - 1);
    await Navigator.of(context).push(MaterialPageRoute(
      builder: (_) => ReaderPage(
        book: e.book,
        chapters: chapters,
        initialIndex: idx,
        initialPara: e.bookmark.paraIndex,
      ),
    ));
    _load();
  }

  Future<void> _delete(BookmarkWithBook e) async {
    final id = e.bookmark.id;
    if (id == null) return;
    await context.read<LibraryService>().removeBookmark(id);
    if (!mounted) return;
    setState(() => _items.removeWhere((x) => x.bookmark.id == id));
    ScaffoldMessenger.of(context)
        .showSnackBar(const SnackBar(content: Text('已刪除書籤')));
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('書籤')),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : _items.isEmpty
              ? const Center(
                  child: Padding(
                    padding: EdgeInsets.all(24),
                    child: Text(
                      '還沒有書籤。\n在閱讀器裡長按任一段落，選「把這段加入書籤」。',
                      textAlign: TextAlign.center,
                      style: TextStyle(fontSize: 13),
                    ),
                  ),
                )
              : RefreshIndicator(
                  onRefresh: _load,
                  child: ListView.separated(
                    itemCount: _items.length,
                    separatorBuilder: (_, _) => const Divider(height: 1),
                    itemBuilder: (context, i) {
                      final e = _items[i];
                      final bm = e.bookmark;
                      final chapter = bm.chapterTitle.isNotEmpty
                          ? bm.chapterTitle
                          : '第 ${bm.chapterIndex + 1} 章';
                      return ListTile(
                        leading: Icon(Icons.bookmark,
                            color: Theme.of(context).colorScheme.primary),
                        title: Text(
                          e.book.title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                              fontSize: 14, fontWeight: FontWeight.w600),
                        ),
                        subtitle: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              '$chapter・第 ${bm.paraIndex + 1} 段',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(fontSize: 12),
                            ),
                            if (bm.preview.isNotEmpty)
                              Text(
                                bm.preview,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                    fontSize: 12, color: Colors.grey.shade600),
                              ),
                          ],
                        ),
                        isThreeLine: bm.preview.isNotEmpty,
                        trailing: IconButton(
                          tooltip: '刪除書籤',
                          icon: const Icon(Icons.delete_outline, size: 20),
                          onPressed: () => _delete(e),
                        ),
                        onTap: () => _open(e),
                      );
                    },
                  ),
                ),
    );
  }
}
