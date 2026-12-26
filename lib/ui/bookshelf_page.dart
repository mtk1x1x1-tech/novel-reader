import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../l10n/strings.dart';
import '../models/models.dart';
import '../services/db.dart';
import '../services/download_manager.dart';
import '../services/library_service.dart';
import '../services/settings.dart';
import '../sources/source_registry.dart';
import 'book_detail_page.dart';
import 'bookmarks_page.dart';
import 'cover_page.dart';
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
  final failed = <String>[];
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
        failed.add(b.title);
      }
      // 每本書之間留間隔：一次掃多本會被 CF 當成爬蟲
      await Future<void>.delayed(const Duration(seconds: 2));
    }
  } finally {
    _sweeping = false;
    _lastSweep = DateTime.now();
  }
  if (failed.isNotEmpty && context.mounted) {
    final shown = failed.length > 3
        ? '${failed.length} 本無法更新（網路或站點問題），打開書架重試'
        : '${failed.length} 本無法更新：${failed.join('、')}（網路或站點問題）';
    ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(shown), duration: const Duration(seconds: 4)));
  }
}

/// 書架：已收藏的書、閱讀進度、更新徽章
class BookshelfPage extends StatefulWidget {
  const BookshelfPage({super.key});

  @override
  State<BookshelfPage> createState() => _BookshelfPageState();
}

class _BookshelfPageState extends State<BookshelfPage> {
  /// 資料夾篩選：null = 全部、'' = 未分類、其他 = 指定資料夾
  String? _folderFilter;

  /// 標籤篩選：null = 不限
  String? _tagFilter;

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

  List<Book> _filtered(List<Book> books) {
    return books.where((b) {
      if (_folderFilter != null) {
        final f = (b.folder == null || b.folder!.isEmpty) ? '' : b.folder!;
        if (f != _folderFilter) return false;
      }
      if (_tagFilter != null && !b.tags.contains(_tagFilter)) return false;
      return true;
    }).toList();
  }

  /// 所有書籍用過的標籤（去重、排序）
  List<String> _allTags(List<Book> books) {
    final set = <String>{};
    for (final b in books) {
      set.addAll(b.tags);
    }
    final list = set.toList()..sort();
    return list;
  }

  Future<void> _changeSort(int v) async {
    final settings = context.read<SettingsService>();
    final library = context.read<LibraryService>();
    await settings.setShelfSortIndex(v);
    await library.load(sortMode: v);
  }

  @override
  Widget build(BuildContext context) {
    final library = context.watch<LibraryService>();
    final settings = context.watch<SettingsService>();
    final books = _filtered(library.books);
    final tags = _allTags(library.books);
    final hasFilters = library.folders.isNotEmpty || tags.isNotEmpty;

    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 4, 0),
          child: Row(
            children: [
              Expanded(
                child: Text(
                    S.shelfCount(books.length, library.books.length),
                    style: Theme.of(context).textTheme.titleLarge),
              ),
              IconButton(
                tooltip: '書籤',
                icon: const Icon(Icons.bookmarks_outlined),
                onPressed: () => Navigator.of(context).push(
                  MaterialPageRoute(builder: (_) => const BookmarksPage()),
                ),
              ),
              PopupMenuButton<int>(
                tooltip: S.sortBy,
                icon: const Icon(Icons.sort),
                initialValue: settings.shelfSortIndex,
                onSelected: _changeSort,
                itemBuilder: (_) => const [
                  PopupMenuItem(value: 0, child: Text(S.sortRecent)),
                  PopupMenuItem(value: 1, child: Text(S.sortAdded)),
                  PopupMenuItem(value: 2, child: Text(S.sortTitle)),
                  PopupMenuItem(value: 3, child: Text(S.sortUpdated)),
                ],
              ),
              IconButton(
                tooltip: S.settings,
                icon: const Icon(Icons.settings_outlined),
                onPressed: () => Navigator.of(context).push(
                  MaterialPageRoute(builder: (_) => const SettingsPage()),
                ),
              ),
            ],
          ),
        ),
        if (hasFilters)
          _FilterBar(
            folders: library.folders,
            tags: tags,
            folderFilter: _folderFilter,
            tagFilter: _tagFilter,
            onFolder: (v) => setState(() => _folderFilter = v),
            onTag: (v) => setState(() => _tagFilter = v),
          ),
        Expanded(
          child: books.isEmpty
              ? (library.books.isEmpty ? _emptyView(context) : _noMatchView(context))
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

  Widget _noMatchView(BuildContext context) {
    return Center(
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Icon(Icons.filter_alt_off_outlined,
              size: 56, color: Theme.of(context).disabledColor),
          const SizedBox(height: 12),
          const Text(S.filterNoMatch),
          const SizedBox(height: 8),
          TextButton(
            onPressed: () => setState(() {
              _folderFilter = null;
              _tagFilter = null;
            }),
            child: const Text(S.filterClear),
          ),
        ],
      ),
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
          Text(S.shelfEmpty, style: Theme.of(context).textTheme.titleMedium),
          const SizedBox(height: 8),
          Text(S.shelfEmptyHint,
              style: Theme.of(context).textTheme.bodySmall),
        ],
      ),
    );
  }

}

/// 資料夾／標籤篩選列
class _FilterBar extends StatelessWidget {
  final List<String> folders;
  final List<String> tags;
  final String? folderFilter;
  final String? tagFilter;
  final ValueChanged<String?> onFolder;
  final ValueChanged<String?> onTag;

  const _FilterBar({
    required this.folders,
    required this.tags,
    required this.folderFilter,
    required this.tagFilter,
    required this.onFolder,
    required this.onTag,
  });

  @override
  Widget build(BuildContext context) {
    // 觸控目標：chip 用預設大小（≥ 42px 高）、列高 52；
    // 標籤固定在左側不跟著捲動，chip 區可橫向滑動。
    Widget row(String label, List<({String value, String text})> items,
        String? selected, ValueChanged<String?> onSelect) {
      return SizedBox(
        height: 52,
        child: Row(
          children: [
            Padding(
              padding: const EdgeInsets.only(left: 16, right: 8),
              child: Text(label,
                  style: TextStyle(
                      fontSize: 13, color: Theme.of(context).disabledColor)),
            ),
            Expanded(
              child: ListView(
                scrollDirection: Axis.horizontal,
                padding: const EdgeInsets.symmetric(vertical: 6),
                children: [
                  for (final it in items)
                    Padding(
                      padding: const EdgeInsets.only(right: 8),
                      child: ChoiceChip(
                        label: Text(it.text, style: const TextStyle(fontSize: 13)),
                        selected: selected == it.value,
                        onSelected: (_) =>
                            onSelect(selected == it.value ? null : it.value),
                      ),
                    ),
                ],
              ),
            ),
          ],
        ),
      );
    }

    return Column(
      children: [
        if (folders.isNotEmpty)
          row(
            '書單',
            [
              (value: '', text: '未分類'),
              for (final f in folders) (value: f, text: f),
            ],
            folderFilter,
            onFolder,
          ),
        if (tags.isNotEmpty)
          row(
            '標籤',
            [for (final t in tags) (value: t, text: t)],
            tagFilter,
            onTag,
          ),
      ],
    );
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
                  CoverImage(
                    url: book.coverUrl,
                    userAgent: source.userAgent,
                    baseUrl: source.baseUrl,
                    title: book.title,
                    author: book.author,
                  ),
                  // 卡片選單（移除等）—— 40x40 觸控目標，離卡片角落有留邊
                  Positioned(
                    left: 4,
                    top: 4,
                    child: SizedBox(
                      width: 40,
                      height: 40,
                      child: Material(
                        color: Colors.black54,
                        borderRadius: BorderRadius.circular(12),
                        clipBehavior: Clip.antiAlias,
                        child: PopupMenuButton<String>(
                          padding: EdgeInsets.zero,
                          iconSize: 24,
                          icon: const Icon(Icons.more_vert,
                              color: Colors.white),
                          onSelected: (v) async {
                            if (v == 'remove') {
                              await library.removeBook(book.id!);
                            } else if (v == 'detail') {
                              if (context.mounted) {
                                Navigator.of(context).push(MaterialPageRoute(
                                  builder: (_) => BookDetailPage(bookId: book.id),
                                ));
                              }
                            } else if (v == 'cover') {
                              if (context.mounted) {
                                await showCoverSheet(context, book);
                              }
                            } else if (v == 'meta') {
                              if (context.mounted) await editBookMeta(context, book);
                            }
                          },
                          itemBuilder: (_) => const [
                            PopupMenuItem(value: 'detail', child: Text(S.bookDetail)),
                            PopupMenuItem(
                                value: 'cover', child: Text(S.coverChange)),
                            PopupMenuItem(
                                value: 'meta', child: Text(S.bookMeta)),
                            PopupMenuItem(
                                value: 'remove',
                                child: Text(S.removeFromShelf,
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
                            ? S.cardReading(
                                book.lastChapterIndex + 1, book.totalChapters)
                            : S.cardTotal(book.totalChapters),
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
                    book.author ?? S.unknownAuthor,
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
              title: const Text(S.bookDetail),
              onTap: () {
                Navigator.of(ctx).pop();
                Navigator.of(context).push(MaterialPageRoute(
                  builder: (_) => BookDetailPage(bookId: book.id),
                ));
              },
            ),
            ListTile(
              leading: const Icon(Icons.image_outlined),
              title: const Text(S.coverChange),
              onTap: () async {
                Navigator.of(ctx).pop();
                if (context.mounted) await showCoverSheet(context, book);
              },
            ),
            ListTile(
              leading: const Icon(Icons.folder_outlined),
              title: const Text(S.bookMeta),
              onTap: () async {
                Navigator.of(ctx).pop();
                if (context.mounted) await editBookMeta(context, book);
              },
            ),
            ListTile(
              leading: const Icon(Icons.delete_outline),
              title: const Text(S.removeFromShelf),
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

/// 編輯一本書的書單（資料夾）與標籤
Future<void> editBookMeta(BuildContext context, Book book) async {
  final library = context.read<LibraryService>();
  final folderCtrl = TextEditingController(text: book.folder ?? '');
  final tagCtrl = TextEditingController(text: book.tags.join('、'));
  try {
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text(S.bookMeta),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text(S.metaFolderLabel,
                  style: TextStyle(fontSize: 13)),
              const SizedBox(height: 6),
              TextField(
                controller: folderCtrl,
                autofocus: true,
                decoration: const InputDecoration(
                    border: OutlineInputBorder(), isDense: true),
              ),
              if (library.folders.isNotEmpty) ...[
                const SizedBox(height: 6),
                Wrap(
                  spacing: 6,
                  children: [
                    for (final f in library.folders)
                      ActionChip(
                        label: Text(f, style: const TextStyle(fontSize: 12)),
                        onPressed: () => folderCtrl.text = f,
                      ),
                  ],
                ),
              ],
              const SizedBox(height: 14),
              const Text(S.metaTagsLabel,
                  style: TextStyle(fontSize: 13)),
              const SizedBox(height: 6),
              TextField(
                controller: tagCtrl,
                decoration: const InputDecoration(
                    border: OutlineInputBorder(), isDense: true),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(c, false), child: const Text(S.cancel)),
          FilledButton(
              onPressed: () => Navigator.pop(c, true), child: const Text(S.save)),
        ],
      ),
    );
    if (ok == true && book.id != null) {
      await library.setFolder(book.id!, folderCtrl.text);
      await library.setTags(
          book.id!, tagCtrl.text.split(RegExp(r'[,，、]')).toList());
    }
  } finally {
    folderCtrl.dispose();
    tagCtrl.dispose();
  }
}
