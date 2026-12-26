import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../l10n/strings.dart';
import '../models/models.dart';
import '../services/cf_solver.dart';
import '../services/db.dart';
import '../services/download_manager.dart';
import '../services/http_service.dart';
import '../services/library_service.dart';
import '../services/settings.dart';
import '../sources/novel_source.dart';
import '../sources/source_registry.dart';
import 'cover_page.dart';
import 'guards.dart';
import 'reader_page.dart';
import 'widgets.dart';

/// 書籍詳情：書況、目錄、加入書架、開始閱讀、批次下載、檢查更新
class BookDetailPage extends StatefulWidget {
  final int? bookId; // 從書架進入
  final String? sourceId; // 從搜尋/貼網址進入
  final String? bookKey;
  final String? chapterKey; // 貼網址帶章節時，開書直接跳該章
  final Book? bookHint; // 搜尋結果已有的資料，先顯示

  const BookDetailPage({
    super.key,
    this.bookId,
    this.sourceId,
    this.bookKey,
    this.chapterKey,
    this.bookHint,
  });

  @override
  State<BookDetailPage> createState() => _BookDetailPageState();
}

class _BookDetailPageState extends State<BookDetailPage> {
  Book? _book;
  List<ChapterRef> _chapters = [];
  bool _inShelf = false;
  bool _loading = true;
  bool _busy = false;
  String? _error;
  bool _reversed = false;
  String? _orderKey; // "sourceId:bookKey"，用來記住這本書的目錄排序
  int _downloaded = 0;
  List<Bookmark> _bookmarks = []; // 這本書的書籤（段落級，從閱讀器長按加入）


  final ScrollController _listCtrl = ScrollController();
  final GlobalKey _headerKey = GlobalKey();
  final GlobalKey _lastReadKey = GlobalKey();

  LibraryService get _library => context.read<LibraryService>();
  SourceRegistry get _registry => context.read<SourceRegistry>();
  AppDatabase get _db => context.read<AppDatabase>();
  DownloadManager get _downloads => context.read<DownloadManager>();

  @override
  void initState() {
    super.initState();
    _load();
  }

  /// 套用「這本書」上次選的目錄排序（每本書各自記住）
  void _applySavedOrder() {
    final b = _book;
    if (b == null) return;
    final key = '${b.sourceId}:${b.bookKey}';
    _orderKey = key;
    _reversed = context.read<SettingsService>().chapterReversedFor(key);
  }

  @override
  void dispose() {
    _listCtrl.dispose();
    super.dispose();
  }

  NovelSource get _source => _registry.byId(_book!.sourceId);

  /// 這本書的書源是否已失效（被刪除／不存在）
  bool _isSourceMissing(Book? b) =>
      b != null && _registry.byId(b.sourceId) is MissingSource;

  Future<void> _load() async {
    setState(() { _loading = true; _error = null; });
    try {
      if (widget.bookId != null) {
        final b = await _library.findById(widget.bookId!);
        if (b == null) throw FetchException('找不到這本書');
        if (!mounted) return;
        await _useShelfBook(b);
      } else if (widget.sourceId != null && widget.bookKey != null) {
        final b = await _library.find(widget.sourceId!, widget.bookKey!);
        if (!mounted) return;
        if (b != null) {
          await _useShelfBook(b);
        } else {
          // 未收藏：線上載入詳情 + 目錄
          var detail = await guarded(
              context, () => _registry.byId(widget.sourceId!).bookDetail(widget.bookKey!));
          final hint = widget.bookHint;
          if (hint != null) {
            detail.coverUrl ??= hint.coverUrl;
            detail.intro ??= hint.intro;
          }
          if (!mounted) return;
          final toc = await guarded(
              context, () => _registry.byId(widget.sourceId!).loadToc(widget.bookKey!));
          _book = detail;
          _chapters = toc;
          _inShelf = false;
          _applySavedOrder();
        }
      } else {
        throw FetchException('缺少參數');
      }
      _downloaded = _book?.id == null ? 0 : await _db.downloadedCount(_book!.id!);
    } catch (e) {
      _error = errMsg(e);
    }
    if (mounted) setState(() => _loading = false);
  }

  Future<void> _useShelfBook(Book b) async {
    _book = b;
    _inShelf = true;
    context.read<LibraryService>().clearUpdateBadge(b.id!);
    var chapters = await _library.chaptersOf(b);
    if (chapters.isEmpty) {
      // 書在架上但目錄空（異常狀態）→ 線上補抓
      if (!mounted) return;
      final toc = await guarded(context, () => _registry.byId(b.sourceId).loadToc(b.bookKey));
      await _library.mergeNewChapters(b, toc);
      chapters = await _library.chaptersOf(b);
      _book = await _library.findById(b.id!);
    }
    _chapters = chapters;
    _bookmarks = await _library.bookmarksOf(b.id!);
    _applySavedOrder();
  }

  /// 加入書架（含目錄），回傳入庫後的書
  Future<Book> _addToShelf() async {
    final b = _book!;
    final saved = await _library.saveBookWithToc(b, _chapters);
    _bookmarks = await _library.bookmarksOf(saved.id!);
    if (mounted) {
      setState(() {
        _book = saved;
        _inShelf = true;
      });
    }
    return saved;
  }

  /// 從閱讀器回來後，重新讀取進度與書籤（可能在裡面新增／移除了書籤）
  Future<void> _refreshAfterReading() async {
    final id = _book?.id;
    if (id == null) return;
    final fresh = await _library.findById(id);
    final bms = await _library.bookmarksOf(id);
    if (!mounted) return;
    setState(() {
      if (fresh != null) _book = fresh;
      _bookmarks = bms;
    });
  }

  Future<void> _removeBookmark(Bookmark bm) async {
    if (bm.id == null) return;
    await _library.removeBookmark(bm.id!);
    if (!mounted) return;
    setState(() => _bookmarks.removeWhere((b) => b.id == bm.id));
  }

  /// 點封面 → 更換封面（要已加入書架才能存）
  Future<void> _openCoverSheet(Book book) async {
    final id = book.id;
    if (id == null) {
      ScaffoldMessenger.of(context)
          .showSnackBar(const SnackBar(content: Text(S.coverNeedShelf)));
      return;
    }
    await showCoverSheet(context, book);
    // 面板改的是資料庫與書架上的那本，這裡要重新讀回來才會顯示新封面
    final fresh = await _library.findById(id);
    if (fresh != null && mounted) setState(() => _book = fresh);
  }

  Future<void> _startReading() async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      Book b = _book!;
      if (!_inShelf) b = await _addToShelf();
      var idx = 0;
      final ck = widget.chapterKey;
      if (ck != null) {
        final i = _chapters.indexWhere((c) => c.key == ck);
        if (i >= 0) idx = i;
      } else if (b.lastChapterIndex >= 0 && b.lastChapterIndex < _chapters.length) {
        idx = b.lastChapterIndex;
      }
      if (!mounted) return;
      await Navigator.of(context).push(MaterialPageRoute(
        builder: (_) => ReaderPage(book: b, chapters: _chapters, initialIndex: idx),
      ));
      await _refreshAfterReading();
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(errMsg(e))));
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _batchDownload() async {
    if (_busy) return;
    final undownloaded = _chapters.where((c) => !c.downloaded).toList();
    if (_chapters.isEmpty) {
      ScaffoldMessenger.of(context)
          .showSnackBar(const SnackBar(content: Text('目錄還沒載入')));
      return;
    }
    if (undownloaded.isEmpty) {
      ScaffoldMessenger.of(context)
          .showSnackBar(const SnackBar(content: Text('全部章節都已下載')));
      return;
    }

    final mode = await showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      builder: (c) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Padding(
              padding: EdgeInsets.fromLTRB(16, 0, 16, 6),
              child: Align(
                alignment: Alignment.centerLeft,
                child: Text('批次下載',
                    style:
                        TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
              ),
            ),
            ListTile(
              leading: const Icon(Icons.download_for_offline_outlined),
              title: const Text('全部下載'),
              subtitle: Text('${undownloaded.length} 章未下載（已下載會跳過）'),
              onTap: () => Navigator.pop(c, 'all'),
            ),
            ListTile(
              leading: const Icon(Icons.checklist),
              title: const Text('勾選章節下載'),
              subtitle: const Text('自己挑要下載哪幾章'),
              onTap: () => Navigator.pop(c, 'pick'),
            ),
            const Padding(
              padding: EdgeInsets.fromLTRB(16, 6, 16, 10),
              child: Align(
                alignment: Alignment.centerLeft,
                child: Text(
                  '下載會自動放慢節奏（約 1.2 秒 1 章），避免被網站封鎖',
                  style: TextStyle(fontSize: 11, color: Colors.grey),
                ),
              ),
            ),
          ],
        ),
      ),
    );
    if (mode == null || !mounted) return;

    List<ChapterRef>? picked;
    if (mode == 'pick') {
      picked = await showModalBottomSheet<List<ChapterRef>>(
        context: context,
        isScrollControlled: true,
        showDragHandle: true,
        builder: (_) => _ChapterPickerSheet(
          chapters: undownloaded,
          reversed: _reversed,
        ),
      );
      if (!mounted) return;
      if (picked == null || picked.isEmpty) return;
    }

    setState(() => _busy = true);
    try {
      Book b = _book!;
      if (!_inShelf) b = await _addToShelf();
      if (mode == 'all') {
        await _downloads.enqueueBook(b);
      } else {
        await _downloads.enqueueChapters(b, picked!);
      }
      if (!mounted) return;
      final n = mode == 'all' ? undownloaded.length : picked!.length;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text('已排入下載：$n 章（會自動控制速度）')));
      setState(() {});
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(errMsg(e))));
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _checkUpdates() async {
    if (_busy) return;
    final b = _book!;
    if (!_inShelf) {
      ScaffoldMessenger.of(context)
          .showSnackBar(const SnackBar(content: Text('請先加入書架，才能檢查更新')));
      return;
    }
    setState(() => _busy = true);
    try {
      final tail = await guarded(
          context, () => _source.loadToc(b.bookKey, knownChapterCount: b.totalChapters));
      final added = await _library.mergeNewChapters(b, tail);
      final fresh = await _library.findById(b.id!);
      _chapters = await _library.chaptersOf(b);
      if (!mounted) return;
      setState(() => _book = fresh);
      if (added > 0) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text('新增 $added 章')));
        // 有下載紀錄的書自動補抓新章節
        final hadDownloads = await _db.downloadedCount(b.id!);
        if (!mounted) return;
        final auto = context.read<SettingsService>().autoDownloadNew;
        if (auto && hadDownloads > 0) {
          await _downloads.enqueueBook(_book!);
        }
      } else {
        ScaffoldMessenger.of(context)
            .showSnackBar(const SnackBar(content: Text('已是最新')));
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(errMsg(e))));
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final book = _book;
    return Scaffold(
      appBar: AppBar(
        title: Text(book?.title ?? '書籍詳情',
            maxLines: 1, overflow: TextOverflow.ellipsis),
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : _error != null
              ? _ErrorView(
                  message: _error!,
                  onRetry: _load,
                  // 書源失效導致載入失敗時，提供重新綁定的出口
                  onRelink: _isSourceMissing(book) ? _relinkFlow : null,
                )
              : _buildBody(context, book!),
    );
  }

  Widget _buildBody(BuildContext context, Book book) {
    final source = _registry.byId(book.sourceId);
    final chapters = _reversed ? _chapters.reversed.toList() : _chapters;
    // 不再自動捲到「上次閱讀」那一章：目錄上方已有「書籤」可直接續讀，
    // 使用者要從目錄開頭看全部章回。
    return ListView.builder(
      controller: _listCtrl,
      padding: const EdgeInsets.only(bottom: 24),
      itemCount: chapters.length + 1,
      itemBuilder: (context, i) {
        if (i == 0) {
          return KeyedSubtree(
            key: _headerKey,
            child: _buildHeader(context, book, source),
          );
        }
        final ch = chapters[i - 1];
        final globalIdx = ch.index;
        final isLastRead = book.lastChapterIndex == globalIdx;
        return ListTile(
          key: isLastRead ? _lastReadKey : null,
          dense: true,
          leading: Icon(
            ch.downloaded ? Icons.check_circle : Icons.cloud_download_outlined,
            size: 20,
            color: ch.downloaded ? Theme.of(context).colorScheme.primary : null,
          ),
          title: Text(
            ch.title,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
                fontSize: 14,
                color: isLastRead
                    ? Theme.of(context).colorScheme.primary
                    : null,
                fontWeight: isLastRead ? FontWeight.bold : null),
          ),
          trailing: isLastRead
              ? Text('上次閱讀',
                  style: TextStyle(
                    fontSize: 11,
                    color: Theme.of(context).colorScheme.primary,
                  ))
              : null,
          onTap: () => _openChapter(globalIdx),
        );
      },
    );
  }

  Future<void> _openChapter(int idx, {int? para}) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      Book b = _book!;
      if (!_inShelf) b = await _addToShelf();
      if (!mounted) return;
      await Navigator.of(context).push(MaterialPageRoute(
        builder: (_) => ReaderPage(
          book: b,
          chapters: _chapters,
          initialIndex: idx,
          initialPara: para,
        ),
      ));
      await _refreshAfterReading();
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(errMsg(e))));
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  /// 我的書籤清單（段落級）：點擊跳到該章該段，右鍵刪除
  Widget _myBookmarksList(ThemeData theme) {
    if (_bookmarks.isEmpty) return const SizedBox.shrink();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.only(top: 8, bottom: 2),
          child: Text('我的書籤（${_bookmarks.length}）',
              style: theme.textTheme.bodySmall),
        ),
        for (final bm in _bookmarks)
          ListTile(
            dense: true,
            contentPadding: EdgeInsets.zero,
            leading: Icon(Icons.bookmark, size: 18, color: theme.colorScheme.primary),
            title: Text(
              '第 ${bm.chapterIndex + 1} 章・第 ${bm.paraIndex + 1} 段',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
            ),
            subtitle: Text(
              bm.preview,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontSize: 12),
            ),
            trailing: IconButton(
              tooltip: '刪除書籤',
              visualDensity: VisualDensity.compact,
              icon: const Icon(Icons.close, size: 18),
              onPressed: _busy ? null : () => _removeBookmark(bm),
            ),
            onTap: _busy
                ? null
                : () => _openChapter(bm.chapterIndex, para: bm.paraIndex),
          ),
      ],
    );
  }

  /// 書籤區：顯示上次讀到第幾章（可直接續讀），並提供前後各一章快速選取
  Widget _buildBookmarkSection(BuildContext context, Book book) {
    final theme = Theme.of(context);
    final n = _chapters.length;
    final last = book.lastChapterIndex;
    final hasLast = last >= 0 && last < n;

    if (!hasLast) {
      return Card(
        child: Column(
          children: [
            ListTile(
              leading: const Icon(Icons.bookmark_border),
              title: const Text('書籤'),
              subtitle: const Text('還沒有閱讀紀錄；點下方任一章開始閱讀'),
              trailing: n > 0
                  ? TextButton(
                      onPressed: _busy ? null : () => _openChapter(0),
                      child: const Text('從第 1 章'),
                    )
                  : null,
            ),
            if (_bookmarks.isNotEmpty)
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 0, 12, 8),
                child: _myBookmarksList(theme),
              ),
          ],
        ),
      );
    }

    final quick = <int>{last - 1, last, last + 1}
        .where((i) => i >= 0 && i < n)
        .toList()
      ..sort();

    return Card(
      color: theme.colorScheme.secondaryContainer,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 10, 12, 6),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(Icons.bookmark, size: 18, color: theme.colorScheme.primary),
                const SizedBox(width: 6),
                Text('書籤：上次讀到第 ${last + 1} 章',
                    style: theme.textTheme.titleSmall),
              ],
            ),
            const SizedBox(height: 4),
            Text(_chapters[last].title,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.bodyMedium),
            const SizedBox(height: 8),
            Row(
              children: [
                FilledButton.icon(
                  onPressed: _busy ? null : () => _openChapter(last),
                  icon: const Icon(Icons.play_arrow, size: 18),
                  label: const Text('繼續閱讀'),
                ),
                const SizedBox(width: 10),
                Flexible(
                  child: Text(
                    (book.lastPara >= 0 || book.lastOffset > 0.02)
                        ? '（會回到上次的段落）'
                        : '',
                    style: theme.textTheme.bodySmall,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 6),
            Text('快速選取', style: theme.textTheme.bodySmall),
            for (final i in quick)
              ListTile(
                dense: true,
                contentPadding: EdgeInsets.zero,
                leading: Icon(
                  i == last ? Icons.bookmark : Icons.article_outlined,
                  size: 18,
                  color: i == last ? theme.colorScheme.primary : null,
                ),
                title: Text(
                  _chapters[i].title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 14,
                    fontWeight: i == last ? FontWeight.bold : null,
                    color: i == last ? theme.colorScheme.primary : null,
                  ),
                ),
                trailing: Text(
                  i == last ? '上次' : (i < last ? '上一章' : '下一章'),
                  style: TextStyle(fontSize: 11, color: theme.colorScheme.primary),
                ),
                onTap: () => _openChapter(i),
              ),
            _myBookmarksList(theme),
          ],
        ),
      ),
    );
  }

  Widget _buildHeader(BuildContext context, Book book, NovelSource source) {
    return Padding(
      padding: const EdgeInsets.all(12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // 書源失效警示（B5：書源被刪除／不存在時給明確出路）
          if (_isSourceMissing(book)) ...[
            _SourceMissingCard(onRelink: _relinkFlow),
            const SizedBox(height: 12),
          ],
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              GestureDetector(
                onTap: () => _openCoverSheet(book),
                child: SizedBox(
                  width: 96,
                  height: 134,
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
                      // 點封面即可更換（沒有封面時也看得到這個提示）
                      Positioned(
                        right: 0,
                        bottom: 0,
                        child: Container(
                          padding: const EdgeInsets.all(4),
                          decoration: const BoxDecoration(
                            color: Colors.black54,
                            borderRadius:
                                BorderRadius.only(topLeft: Radius.circular(8)),
                          ),
                          child: const Icon(Icons.photo_camera_outlined,
                              size: 15, color: Colors.white),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(book.title,
                        style: Theme.of(context).textTheme.titleMedium,
                        maxLines: 2, overflow: TextOverflow.ellipsis),
                    const SizedBox(height: 6),
                    Text('作者：${book.author ?? '未知'}', style: const TextStyle(fontSize: 13)),
                    if (book.category != null)
                      Text('分類：${book.category}', style: const TextStyle(fontSize: 13)),
                    Text('狀態：${book.status ?? '未知'}', style: const TextStyle(fontSize: 13)),
                    Text(
                      '章節：${_chapters.isEmpty ? book.totalChapters : _chapters.length}'
                      '${_downloaded > 0 ? '（已下載 $_downloaded）' : ''}',
                      style: const TextStyle(fontSize: 13),
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          if (book.intro != null && book.intro!.isNotEmpty)
            Text(
              book.intro!,
              style: const TextStyle(fontSize: 13, height: 1.5),
              maxLines: 4,
              overflow: TextOverflow.ellipsis,
            ),
          const SizedBox(height: 12),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              if (!_inShelf)
                FilledButton.icon(
                  onPressed: _busy ? null : _addToShelf,
                  icon: const Icon(Icons.bookmark_add_outlined, size: 18),
                  label: const Text('加入書架'),
                ),
              FilledButton.icon(
                onPressed: _busy ? null : _startReading,
                icon: const Icon(Icons.menu_book_outlined, size: 18),
                label: Text(book.lastChapterIndex >= 0 && _inShelf ? '繼續閱讀' : '開始閱讀'),
              ),
              FilledButton.tonalIcon(
                onPressed: _busy ? null : _batchDownload,
                icon: const Icon(Icons.download_for_offline_outlined, size: 18),
                label: const Text('批次下載'),
              ),
              FilledButton.tonalIcon(
                onPressed: _busy ? null : _checkUpdates,
                icon: const Icon(Icons.sync_outlined, size: 18),
                label: const Text('檢查更新'),
              ),
            ],
          ),
          if (_inShelf) _DownloadProgressCard(bookId: book.id!, onSolveCf: _solveCf),
          const SizedBox(height: 12),
          // 第一區：書籤 + 快速選取（上次閱讀的前／後各一章）
          _buildBookmarkSection(context, book),
          const SizedBox(height: 12),
          Row(
            children: [
              Text('全部章回（${_chapters.length}）',
                  style: Theme.of(context).textTheme.titleSmall),
              const Spacer(),
              SegmentedButton<bool>(
                segments: const [
                  ButtonSegment(value: false, label: Text('正序')),
                  ButtonSegment(value: true, label: Text('倒序')),
                ],
                selected: {_reversed},
                onSelectionChanged: _chapters.isEmpty
                    ? null
                    : (v) {
                        setState(() => _reversed = v.first);
                        // 只記住「這本書」的選擇，下次進這本的目錄直接沿用
                        final key = _orderKey ??
                            '${_book!.sourceId}:${_book!.bookKey}';
                        _orderKey = key;
                        context
                            .read<SettingsService>()
                            .setChapterReversed(key, v.first);
                      },
                showSelectedIcon: false,
              ),
            ],
          ),
          const Divider(height: 16),
        ],
      ),
    );
  }

  Future<void> _solveCf(BuildContext context, DownloadManager downloads) async {
    final http = context.read<HttpService>();
    final ok = await CfSolver.solve(
      context,
      http,
      url: _book?.sourceId != null ? _source.baseUrl : 'https://twkan.com/',
    );
    if (ok && _book != null) downloads.resume(_book!.id!);
  }

  /// 書源失效 → 重新綁定到其他書源（B5）
  Future<void> _relinkFlow() async {
    final b = _book;
    if (b == null || b.id == null || _busy) return;
    final ctrl = TextEditingController();
    try {
      final ok = await showDialog<bool>(
        context: context,
        builder: (c) => AlertDialog(
          title: const Text('重新綁定書源'),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                    '這本書原本的書源已失效（被刪除或不存在）。\n\n'
                    '已下載的章節仍可閱讀。\n'
                    '貼上這本書在「其他書源」的網址，即可重新綁定、繼續追新章。\n'
                    '（舊的目錄與閱讀進度會重置）',
                    style: TextStyle(fontSize: 13)),
                const SizedBox(height: 12),
                TextField(
                  controller: ctrl,
                  autofocus: true,
                  decoration: const InputDecoration(
                    hintText: '貼上書籍頁網址，例：https://…/book/123.html',
                    border: OutlineInputBorder(),
                    isDense: true,
                  ),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(c, false), child: const Text('取消')),
            FilledButton(
                onPressed: () => Navigator.pop(c, true),
                child: const Text('重新綁定')),
          ],
        ),
      );
      if (ok != true || !mounted) return;
      final input = ctrl.text.trim();
      final match = input.isEmpty ? null : _registry.matchUrl(input);
      if (match == null) {
        final hosts = _registry.supportedHosts();
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
            content: Text(hosts.isEmpty
                ? '無法辨識這個網址'
                : '無法辨識這個網址。目前支援：${hosts.join('、')}')));
        return;
      }
      if (match.source.id == b.sourceId && match.bookKey == b.bookKey) {
        ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(content: Text('這是原本（失效）書源的網址，請改貼其他書源的')));
        return;
      }
      setState(() => _busy = true);
      final done = await _library.relink(b.id!, match.source.id, match.bookKey);
      if (!mounted) return;
      if (!done) {
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
            content: Text('這本書已經在書架上了（同一個書源不能重複）')));
        return;
      }
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text('已重新綁定到「${match.source.name}」，重新載入目錄中…')));
      await _load();
    } finally {
      ctrl.dispose();
      if (mounted) setState(() => _busy = false);
    }
  }
}

/// 書源失效警示卡（放在書籍詳情頁最上方）
class _SourceMissingCard extends StatelessWidget {
  final Future<void> Function() onRelink;
  const _SourceMissingCard({required this.onRelink});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Card(
      color: theme.colorScheme.errorContainer,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 10, 12, 12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(children: [
              Icon(Icons.warning_amber_rounded,
                  size: 20, color: theme.colorScheme.onErrorContainer),
              const SizedBox(width: 6),
              Expanded(
                child: Text('書源已失效，無法檢查更新或下載新章',
                    style: TextStyle(
                        fontWeight: FontWeight.bold,
                        color: theme.colorScheme.onErrorContainer)),
              ),
            ]),
            const SizedBox(height: 6),
            Text('已下載的章節仍可閱讀。要繼續追更新的話，可以重新綁定到其他書源。',
                style: TextStyle(
                    fontSize: 12, color: theme.colorScheme.onErrorContainer)),
            const SizedBox(height: 10),
            FilledButton.icon(
              onPressed: onRelink,
              icon: const Icon(Icons.link, size: 18),
              label: const Text('重新綁定到其他書源'),
            ),
          ],
        ),
      ),
    );
  }
}

/// 即時下載進度（用 record selector 精準重建）
class _DownloadProgressCard extends StatelessWidget {
  final int bookId;
  final Future<void> Function(BuildContext, DownloadManager) onSolveCf;
  const _DownloadProgressCard({required this.bookId, required this.onSolveCf});

  @override
  Widget build(BuildContext context) {
    final downloads = context.watch<DownloadManager>();
    final st = downloads.stateOf(bookId);
    if (st == null) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(top: 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: LinearProgressIndicator(
                  value: st.total <= 0 ? 1 : (st.done / st.total).clamp(0, 1),
                ),
              ),
              const SizedBox(width: 12),
              Text('下載進度 ${st.done} / ${st.total}'
                  '${st.failed > 0 ? '（失敗 ${st.failed}）' : ''}',
                  style: const TextStyle(fontSize: 12)),
              if (st.running)
                IconButton(
                  icon: const Icon(Icons.pause_circle_outline, size: 20),
                  tooltip: '暫停',
                  onPressed: () => downloads.pause(bookId),
                )
              else if (st.cfBlocked)
                FilledButton.tonal(
                  onPressed: () => onSolveCf(context, downloads),
                  child: const Text('重新驗證'),
                )
              else if (st.paused || st.failed > 0)
                IconButton(
                  icon: const Icon(Icons.play_circle_outline, size: 20),
                  tooltip: st.failed > 0 ? '重試' : '繼續',
                  onPressed: () => downloads.resume(bookId),
                ),
            ],
          ),
          if (st.error != null)
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Text(
                st.error!,
                maxLines: 3,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                    fontSize: 11,
                    color: Theme.of(context).colorScheme.error),
              ),
            ),
        ],
      ),
    );
  }
}

class _ErrorView extends StatelessWidget {
  final String message;
  final VoidCallback onRetry;
  final Future<void> Function()? onRelink;
  const _ErrorView({required this.message, required this.onRetry, this.onRelink});

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Text(message, textAlign: TextAlign.center),
            const SizedBox(height: 16),
            FilledButton(onPressed: onRetry, child: const Text('重試')),
            if (onRelink != null) ...[
              const SizedBox(height: 8),
              OutlinedButton.icon(
                onPressed: onRelink,
                icon: const Icon(Icons.link, size: 18),
                label: const Text('重新綁定到其他書源'),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

/// 勾選要下載的章節（只列出還沒下載的）
///
/// [reversed] 沿用書本目錄頁目前的排序方向：目錄頁切到倒序時，
/// 這裡也從最後一章列出，避免「目錄倒序、勾選卻變正序」的跳動，
/// 同時讓 enqueueChapters 的實際下載順序跟清單看到的順序一致。
class _ChapterPickerSheet extends StatefulWidget {
  final List<ChapterRef> chapters;
  final bool reversed;
  const _ChapterPickerSheet({required this.chapters, this.reversed = false});

  @override
  State<_ChapterPickerSheet> createState() => _ChapterPickerSheetState();
}

class _ChapterPickerSheetState extends State<_ChapterPickerSheet> {
  /// 清單顯示用：依目錄的排序方向排好（widget.chapters 本身是書本順序）
  late final List<ChapterRef> _list =
      widget.reversed
          ? widget.chapters.reversed.toList(growable: false)
          : List<ChapterRef>.unmodifiable(widget.chapters);

  late final Set<String> _sel =
      _list.map((c) => c.key).toSet();

  @override
  Widget build(BuildContext context) {
    final height = MediaQuery.of(context).size.height * 0.8;
    return SizedBox(
      height: height,
      child: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 8, 4),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    // 顯示目前排序，讓使用者知道清單跟目錄是同一方向
                    '已選 ${_sel.length} / ${_list.length} 章'
                    '（${widget.reversed ? '倒序：最新在上' : '正序：第 1 章在上'}）',
                    style: const TextStyle(
                        fontSize: 15, fontWeight: FontWeight.bold),
                  ),
                ),
                TextButton(
                  onPressed: () => setState(() {
                    _sel
                      ..clear()
                      ..addAll(_list.map((c) => c.key));
                  }),
                  child: const Text('全選'),
                ),
                TextButton(
                  onPressed: () => setState(() => _sel.clear()),
                  child: const Text('全不選'),
                ),
              ],
            ),
          ),
          const Divider(height: 1),
          Expanded(
            child: ListView.builder(
              itemCount: _list.length,
              itemBuilder: (c, i) {
                final ch = _list[i];
                final checked = _sel.contains(ch.key);
                return CheckboxListTile(
                  dense: true,
                  value: checked,
                  onChanged: (v) => setState(() {
                    if (v == true) {
                      _sel.add(ch.key);
                    } else {
                      _sel.remove(ch.key);
                    }
                  }),
                  title: Text(
                    ch.title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontSize: 13),
                  ),
                  subtitle: Text('第 ${ch.index + 1} 章',
                      style: const TextStyle(fontSize: 11)),
                );
              },
            ),
          ),
          const Divider(height: 1),
          Padding(
            padding: const EdgeInsets.all(12),
            child: SizedBox(
              width: double.infinity,
              child: FilledButton(
                onPressed: _sel.isEmpty
                    ? null
                    // 依清單（畫面）的排列順序回傳，下載順序就跟看到的順序一致
                    : () => Navigator.pop(
                         context, _list.where((c) => _sel.contains(c.key)).toList()),
                child: Text(_sel.isEmpty
                    ? '請至少選 1 章'
                    : '開始下載（${_sel.length} 章）'),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

