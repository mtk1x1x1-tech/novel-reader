import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../models/models.dart';
import '../services/db.dart';
import '../services/download_manager.dart';
import '../services/library_service.dart';
import '../services/settings.dart';
import '../sources/source_registry.dart';
import 'book_detail_page.dart';
import 'settings_page.dart';
import 'widgets.dart';

bool _sweeping = false;
DateTime? _lastSweep;

/// 書架更新掃描：進入書架頁/切到書架分頁時自動執行（5 分鐘節流），
/// [force] 為 true 時強制執行（下拉更新）。
Future<void> maybeSweepUpdates(BuildContext context, {bool force = false}) async {
  final library = context.read<LibraryService>();
  if (library.books.isEmpty) return;
  if (_sweeping) return;
  final now = DateTime.now();
  if (!force &&
      _lastSweep != null &&
      now.difference(_lastSweep!) < const Duration(minutes: 5)) {
    return;
  }
  _sweeping = true;
  try {
    final registry = context.read<SourceRegistry>();
    final downloads = context.read<DownloadManager>();
    final db = context.read<AppDatabase>();
    final settings = context.read<SettingsService>();
    for (final b in List<Book>.of(library.books)) {
      final id = b.id;
      if (id == null) continue;
      try {
        final src = registry.byId(b.sourceId);
        final tail =
            await src.loadToc(b.bookKey, knownChapterCount: b.totalChapters);
        final added = await library.mergeNewChapters(b, tail);
        if (added > 0) {
          // 有下載紀錄且開啟自動下載 → 直接補抓新章節
          if (settings.autoDownloadNew) {
            final dl = await db.downloadedCount(id);
            if (dl > 0) {
              final fresh = await library.findById(id);
              if (fresh != null) await downloads.enqueueBook(fresh);
            }
          }
        }
      } catch (_) {
        // 個別書籍失敗（網路/Cloudflare/站點問題）不中斷整體掃描
      }
      // 每本書之間留間隔：一次掃多本會被 CF 當成爬蟲
      await Future<void>.delayed(const Duration(seconds: 2));
    }
  } finally {
    _sweeping = false;
    _lastSweep = DateTime.now();
  }
}

/// 書架：已收藏的書、閱讀進度、更新徽章
class BookshelfPage extends StatefulWidget {
  const BookshelfPage({super.key});

  @override
  State<BookshelfPage> createState() => _BookshelfPageState();
}

class _BookshelfPageState extends State<BookshelfPage> {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) maybeSweepUpdates(context);
    });
  }

  Future<void> _refresh() async {
    await context.read<LibraryService>().load();
    if (mounted) await maybeSweepUpdates(context, force: true);
  }

  @override
  Widget build(BuildContext context) {
    final library = context.watch<LibraryService>();
    final settings = context.watch<SettingsService>();
    final books = _sorted(library.books, settings.shelfSortIndex);

    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 4, 0),
          child: Row(
            children: [
              Expanded(
                child: Text('書架（${library.books.length}）',
                    style: Theme.of(context).textTheme.titleLarge),
              ),
              PopupMenuButton<int>(
                tooltip: '排序',
                icon: const Icon(Icons.sort),
                initialValue: settings.shelfSortIndex,
                onSelected: (v) => settings.setShelfSortIndex(v),
                itemBuilder: (_) => const [
                  PopupMenuItem(value: 0, child: Text('最近閱讀')),
                  PopupMenuItem(value: 1, child: Text('加入時間')),
                  PopupMenuItem(value: 2, child: Text('書名')),
                  PopupMenuItem(value: 3, child: Text('更新時間')),
                ],
              ),
              IconButton(
                tooltip: '設定',
                icon: const Icon(Icons.settings_outlined),
                onPressed: () => Navigator.of(context).push(
                  MaterialPageRoute(builder: (_) => const SettingsPage()),
                ),
              ),
            ],
          ),
        ),
        Expanded(
          child: books.isEmpty
              ? _emptyView(context)
              : RefreshIndicator(
                  onRefresh: _refresh,
                  child: GridView.builder(
                    physics: const AlwaysScrollableScrollPhysics(),
                    padding: const EdgeInsets.all(12),
                    gridDelegate:
                        const SliverGridDelegateWithMaxCrossAxisExtent(
                      maxCrossAxisExtent: 180,
                      childAspectRatio: 0.62,
                      crossAxisSpacing: 12,
                      mainAxisSpacing: 12,
                    ),
                    itemCount: books.length,
                    itemBuilder: (context, i) => _BookCard(book: books[i]),
                  ),
                ),
        ),
      ],
    );
  }

  Widget _emptyView(BuildContext context) {
    return Center(
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Icon(Icons.library_books_outlined,
              size: 72, color: Theme.of(context).disabledColor),
          const SizedBox(height: 16),
          Text('書架還是空的', style: Theme.of(context).textTheme.titleMedium),
          const SizedBox(height: 8),
          Text('到「探索」搜尋小說，或直接貼上小說網址',
              style: Theme.of(context).textTheme.bodySmall),
        ],
      ),
    );
  }

  List<Book> _sorted(List<Book> books, int mode) {
    final list = [...books];
    switch (mode) {
      case 1: // 加入時間
        list.sort((a, b) => (b.addedAt ?? 0).compareTo(a.addedAt ?? 0));
      case 2: // 書名
        list.sort((a, b) => a.title.compareTo(b.title));
      case 3: // 更新時間
        list.sort((a, b) => (b.updatedAt ?? 0).compareTo(a.updatedAt ?? 0));
      default: // 最近閱讀（沒讀過的按加入時間）
        list.sort((a, b) {
          final aT = a.lastReadAt ?? a.addedAt ?? 0;
          final bT = b.lastReadAt ?? b.addedAt ?? 0;
          return bT.compareTo(aT);
        });
    }
    return list;
  }
}

class _BookCard extends StatelessWidget {
  final Book book;
  const _BookCard({required this.book});

  @override
  Widget build(BuildContext context) {
    final library = context.watch<LibraryService>();
    final registry = context.read<SourceRegistry>();
    final source = registry.byId(book.sourceId);
    final badge = library.updateBadges[book.id ?? -1] ?? 0;

    return GestureDetector(
      onTap: () => Navigator.of(context).push(MaterialPageRoute(
        builder: (_) => BookDetailPage(bookId: book.id),
      )),
      onLongPress: () => _showSheet(context, library),
      child: Card(
        clipBehavior: Clip.antiAlias,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Expanded(
              child: Stack(
                fit: StackFit.expand,
                children: [
                  CoverImage(url: book.coverUrl, userAgent: source.userAgent),
                  // 卡片選單（移除等）
                  Positioned(
                    left: 0,
                    top: 0,
                    child: SizedBox(
                      width: 32,
                      height: 32,
                      child: Material(
                        color: Colors.black45,
                        child: PopupMenuButton<String>(
                          padding: EdgeInsets.zero,
                          icon: const Icon(Icons.more_vert,
                              size: 20, color: Colors.white),
                          onSelected: (v) async {
                            if (v == 'remove') {
                              await library.removeBook(book.id!);
                            } else if (v == 'detail') {
                              if (context.mounted) {
                                Navigator.of(context).push(MaterialPageRoute(
                                  builder: (_) => BookDetailPage(bookId: book.id),
                                ));
                              }
                            }
                          },
                          itemBuilder: (_) => const [
                            PopupMenuItem(value: 'detail', child: Text('書籍詳情')),
                            PopupMenuItem(
                                value: 'remove',
                                child: Text('從書架移除',
                                    style: TextStyle(color: Colors.red))),
                          ],
                        ),
                      ),
                    ),
                  ),
                  // 有新章節：明顯的紅點徽章
                  if (badge > 0)
                    Positioned(
                      right: 6,
                      top: 6,
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 7, vertical: 3),
                        decoration: BoxDecoration(
                          color: Colors.red.shade700,
                          borderRadius: BorderRadius.circular(999),
                          boxShadow: const [
                            BoxShadow(color: Colors.black38, blurRadius: 3)
                          ],
                        ),
                        child: Text(
                          '新 $badge',
                          style: const TextStyle(
                            color: Colors.white,
                            fontSize: 12,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                      ),
                    ),
                  Positioned(
                    left: 0,
                    right: 0,
                    bottom: 0,
                    child: Container(
                      color: Colors.black54,
                      padding: const EdgeInsets.symmetric(
                          horizontal: 6, vertical: 3),
                      child: Text(
                        book.lastChapterIndex >= 0
                            ? '讀到第 ${book.lastChapterIndex + 1} 章 / 共 ${book.totalChapters} 章'
                            : '共 ${book.totalChapters} 章',
                        style: const TextStyle(color: Colors.white, fontSize: 11),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                  ),
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.all(6),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    book.title,
                    style: const TextStyle(fontWeight: FontWeight.w600),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  Text(
                    book.author ?? '未知作者',
                    style: TextStyle(
                        fontSize: 11, color: Theme.of(context).disabledColor),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  void _showSheet(BuildContext context, LibraryService library) {
    showModalBottomSheet(
      context: context,
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              leading: const Icon(Icons.menu_book),
              title: const Text('書籍詳情'),
              onTap: () {
                Navigator.of(ctx).pop();
                Navigator.of(context).push(MaterialPageRoute(
                  builder: (_) => BookDetailPage(bookId: book.id),
                ));
              },
            ),
            ListTile(
              leading: const Icon(Icons.delete_outline),
              title: const Text('從書架移除'),
              onTap: () async {
                Navigator.of(ctx).pop();
                await library.removeBook(book.id!);
              },
            ),
          ],
        ),
      ),
    );
  }
}
