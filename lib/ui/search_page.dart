import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../models/models.dart';
import '../services/library_service.dart';
import '../services/settings.dart';
import '../sources/novel_source.dart';
import '../sources/source_registry.dart';
import 'book_detail_page.dart';
import 'guards.dart';
import 'widgets.dart';

/// 探索：選書源、排行榜、搜尋、貼網址
class SearchPage extends StatefulWidget {
  /// 這個分頁目前是否顯示中（IndexedStack 會一次建立所有分頁，
  /// 用這個旗標才知道使用者真的切過來了）
  final bool active;
  const SearchPage({super.key, this.active = false});

  @override
  State<SearchPage> createState() => _SearchPageState();
}

class _SearchPageState extends State<SearchPage> {
  /// SegmentedButton 的「全部書源」代表值（不是真的書源 id）
  static const String _kAll = '__all__';

  final _keywordCtrl = TextEditingController();
  final _urlCtrl = TextEditingController();

  late String _sourceId;
  RankingBoard? _board; // 目前選的排行榜
  int _boardPage = 1;
  bool _boardHasMore = false;
  List<SearchResultItem> _results = [];
  bool _loading = false;
  String? _error;

  // ---- 多源搜尋（全部書源模式）----
  /// sourceId -> 結果（依完成順插入：先回來先顯示，不等最慢的）
  final Map<String, List<SearchResultItem>> _multiResults = {};
  final Map<String, String> _multiErrors = {};
  final Set<String> _multiPending = {};

  bool get _isAll => _sourceId == _kAll;

  @override
  void initState() {
    super.initState();
    final all = context.read<SourceRegistry>().all;
    _sourceId = all.isEmpty ? '' : all.first.id;
    if (widget.active) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _onActivated();
      });
    }
  }

  @override
  void didUpdateWidget(covariant SearchPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    // 切到「探索」分頁時才抓排行榜（開 App 當下不要先跑，會跳 Cloudflare 驗證）
    if (widget.active && !oldWidget.active) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _onActivated();
      });
    }
  }

  /// 分頁被切過來時：沒資料就抓第一個榜，上次失敗就重試同一個榜
  void _onActivated() {
    if (_loading) return;
    // 全部書源模式：沒有榜可載，直接留在原畫面
    if (_isAll) return;
    // 目前選的書源若已被隱藏（書源管理刪除）→ 換成第一個可用書源
    final all = context.read<SourceRegistry>().all;
    if (all.isEmpty) return;
    if (!all.any((s) => s.id == _sourceId)) {
      setState(() {
        _sourceId = all.first.id;
        _results = [];
        _error = null;
        _board = null;
      });
      _loadFirstBoard();
      return;
    }
    final board = _board;
    if (board != null && _error != null) {
      _openBoard(board, page: _boardPage);
      return;
    }
    if (board == null && _results.isEmpty) {
      _loadFirstBoard();
    }
  }

  @override
  void dispose() {
    _keywordCtrl.dispose();
    _urlCtrl.dispose();
    super.dispose();
  }

  NovelSource get _source => context.read<SourceRegistry>().byId(_sourceId);

  /// 已收藏的書（sourceId:bookKey），搜尋結果對上就標「已收藏」
  Set<String> get _collectedKeys => {
    for (final b in context.read<LibraryService>().books)
      '${b.sourceId}:${b.bookKey}'
  };

  void _loadFirstBoard() {
    final boards = _source.boards;
    if (boards.isNotEmpty) {
      _openBoard(boards.first);
    }
  }

  Future<void> _openBoard(RankingBoard board, {int page = 1}) async {
    setState(() {
      _board = board;
      _boardPage = page;
      _loading = true;
      _error = null;
      _results = [];
    });
    try {
      final items = await guarded(context, () => _source.loadBoard(board, page: page));
      if (!mounted) return;
      setState(() {
        _results = items;
        // 有分頁的榜且這頁有內容 → 顯示「更多」
        _boardHasMore = board.paged && items.isNotEmpty;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() => _error = errMsg(e));
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _doSearch() async {
    final kw = _keywordCtrl.text.trim();
    if (kw.isEmpty) return;
    await context.read<SettingsService>().addSearchHistory(kw);
    if (_isAll) {
      await _doSearchAll(kw);
      return;
    }
    setState(() {
      _board = null; // 清除排行榜選取
      _loading = true;
      _error = null;
      _results = [];
    });
    try {
      final results = await guarded(context, () => _source.search(kw));
      if (!mounted) return;
      setState(() => _results = results);
    } catch (e) {
      if (!mounted) return;
      setState(() => _error = errMsg(e));
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  /// 全部書源：同一關鍵字平行搜全部書源。
  /// - 逐源獨立 try/catch：某源掛掉（含 Cloudflare 驗證）只標註該源，
  ///   不中斷其他源，也不跳驗證頁（一次跳五張驗證頁會互相蓋掉）
  /// - 先到先顯示：每源回來就 setState 一次，不等最慢的
  Future<void> _doSearchAll(String kw) async {
    await context.read<SettingsService>().addSearchHistory(kw);
    final sources = context.read<SourceRegistry>().all;
    setState(() {
      _board = null;
      _loading = true;
      _error = null;
      _results = [];
      _multiResults.clear();
      _multiErrors.clear();
      _multiPending
        ..clear()
        ..addAll(sources.map((s) => s.id));
    });
    await Future.wait(sources.map((s) async {
      try {
        final items = await s.search(kw);
        if (!mounted) return;
        setState(() {
          _multiPending.remove(s.id);
          if (items.isNotEmpty) _multiResults[s.id] = items;
        });
      } catch (e) {
        if (!mounted) return;
        setState(() {
          _multiPending.remove(s.id);
          _multiErrors[s.id] = errMsg(e);
        });
      }
    }));
    if (mounted) setState(() => _loading = false);
  }

  void _openUrl() {
    var input = _urlCtrl.text.trim();
    if (input.isEmpty) return;
    if (!input.startsWith('http')) input = 'https://$input';

    final match = context.read<SourceRegistry>().matchUrl(input);
    if (match == null) {
      // 動態產生支援清單（新增書源後提示自動跟上，不再寫死）
      final hosts = context.read<SourceRegistry>().supportedHosts();
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
            content: Text(hosts.isEmpty
                ? '無法辨識這個網址（目前沒有可用的書源）'
                : '無法辨識這個網址。目前支援：${hosts.join('、')} 的書籍頁或目錄頁'),
            duration: const Duration(seconds: 4)),
      );
      return;
    }
    Navigator.of(context).push(MaterialPageRoute(
      builder: (_) => BookDetailPage(
        sourceId: match.source.id,
        bookKey: match.bookKey,
        chapterKey: match.chapterKey,
      ),
    ));
  }

  @override
  Widget build(BuildContext context) {
    final sources = context.read<SourceRegistry>().all;
    final settings = context.watch<SettingsService>();
    final boards = _isAll ? <RankingBoard>[] : _source.boards;

    if (sources.isEmpty) {
      return const Center(
        child: Padding(
          padding: EdgeInsets.all(24),
          child: Text(
            '目前沒有可用的書源。\n\n請到「設定 → 進階 → 書源管理」開啟或新增書源。',
            textAlign: TextAlign.center,
          ),
        ),
      );
    }

    return ListView(
      padding: const EdgeInsets.all(12),
      children: [
        SegmentedButton<String>(
          segments: [
            const ButtonSegment(value: _kAll, label: Text('全部')),
            for (final s in sources)
              ButtonSegment(
                value: s.id,
                label: Text(settings.sourceName(s.id) ??
                    {
                      'twkan': '台灣小說網',
                      'xsw': 'xsw',
                      'zhswx': '宙斯',
                      'shuba': '69書吧',
                    }[s.id] ??
                    s.name),
              ),
          ],
          selected: {_sourceId},
          onSelectionChanged: (v) {
            setState(() {
              _sourceId = v.first;
              _results = [];
              _error = null;
            });
            // 全部書源模式沒有榜；單源模式沿用原本行為（載第一個榜）
            if (!_isAll) _loadFirstBoard();
          },
        ),
        const SizedBox(height: 12),
        TextField(
          controller: _keywordCtrl,
          textInputAction: TextInputAction.search,
          onSubmitted: (_) => _doSearch(),
          decoration: InputDecoration(
            hintText: '輸入書名或作者搜尋',
            prefixIcon: const Icon(Icons.search),
            suffixIcon: IconButton(
              icon: const Icon(Icons.arrow_forward),
              onPressed: _doSearch,
            ),
            border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
            isDense: true,
          ),
        ),
        const SizedBox(height: 12),
        if (settings.searchHistory.isNotEmpty)
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final h in settings.searchHistory)
                ActionChip(
                  label: Text(h),
                  onPressed: () {
                    _keywordCtrl.text = h;
                    _doSearch();
                  },
                ),
            ],
          ),
        const SizedBox(height: 12),
        // 排行榜（全部書源模式沒有「某源的榜」→ 整張收起）
        if (!_isAll)
          Card(
            child: Padding(
              padding: const EdgeInsets.all(10),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Icon(Icons.leaderboard,
                          size: 18, color: Theme.of(context).colorScheme.primary),
                      const SizedBox(width: 6),
                      Text('排行榜',
                          style: Theme.of(context).textTheme.titleSmall),
                    ],
                  ),
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      for (final b in boards)
                        ChoiceChip(
                          label: Text(b.name),
                          selected: _board?.id == b.id && _boardPage == 1,
                          onSelected: (_) => _openBoard(b),
                        ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        const SizedBox(height: 12),
        Card(
          child: Padding(
            padding: const EdgeInsets.all(12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Icon(Icons.link, size: 18, color: Theme.of(context).colorScheme.primary),
                    const SizedBox(width: 6),
                    Text('直接貼小說網址', style: Theme.of(context).textTheme.titleSmall),
                  ],
                ),
                const SizedBox(height: 8),
                Row(
                  children: [
                    Expanded(
                      child: TextField(
                        controller: _urlCtrl,
                        decoration: const InputDecoration(
                          hintText: 'https://twkan.com/book/82888.html',
                          isDense: true,
                          border: OutlineInputBorder(),
                        ),
                        style: const TextStyle(fontSize: 13),
                      ),
                    ),
                    const SizedBox(width: 8),
                    FilledButton(onPressed: _openUrl, child: const Text('開啟')),
                  ],
                ),
              ],
            ),
          ),
        ),
        const SizedBox(height: 16),
        // 搜尋/排行榜結果標題列
        if (_board != null)
          Padding(
            padding: const EdgeInsets.only(left: 4, bottom: 8),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    '排行榜：${_board!.name}（第 $_boardPage 頁）',
                    style: Theme.of(context).textTheme.titleSmall,
                  ),
                ),
                if (_boardHasMore)
                  TextButton.icon(
                    onPressed: _loading ? null : () => _openBoard(_board!, page: _boardPage + 1),
                    icon: const Icon(Icons.expand_more, size: 18),
                    label: const Text('更多'),
                  ),
                IconButton(
                  tooltip: '回第一頁',
                  icon: const Icon(Icons.first_page, size: 20),
                  onPressed: _boardPage == 1 ? null : () => _openBoard(_board!),
                ),
              ],
            ),
          ),
        if (_loading)
          if (_isAll)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 16),
              child: Row(
                children: [
                  const SizedBox(
                      width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2)),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Text(
                      '正在搜尋 ${_multiPending.length} 個書源…（結果依完成先后出現）',
                      style: Theme.of(context).textTheme.bodySmall,
                    ),
                  ),
                ],
              ),
            )
          else
            const Padding(
              padding: EdgeInsets.all(32),
              child: Center(child: CircularProgressIndicator()),
            ),
        if (_error != null && !_isAll)
          Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              children: [
                Text(_error!, style: TextStyle(color: Theme.of(context).colorScheme.error)),
                const SizedBox(height: 8),
                FilledButton.tonal(
                  onPressed: _board != null ? () => _openBoard(_board!, page: _boardPage) : _doSearch,
                  child: const Text('重試'),
                ),
              ],
            ),
          ),
        // ---- 結果區 ----
        if (_isAll) ..._buildMultiResults(context, sources, settings, _collectedKeys)
        else
          for (final item in _results)
            _ResultTile(
                item: item,
                collected: _collectedKeys.contains('${item.sourceId}:${item.bookKey}')),
      ],
    );
  }

  /// 全部書源模式的結果：每源一節（標題＝書源名＋命中數；
  /// 失敗的源顯示錯誤標註；全空時給提示）
  List<Widget> _buildMultiResults(
      BuildContext context, List<NovelSource> sources, SettingsService settings,
      Set<String> collectedKeys) {
    final out = <Widget>[];
    String nameOf(String id) {
      for (final s in sources) {
        if (s.id == id) return settings.sourceName(s.id) ?? s.name;
      }
      return id;
    }

    // 跨源同書合併：書名＋作者相同就只顯示一筆，附其他書源 chip（點 chip 直接換源開書）
    final grouped = <String, List<SearchResultItem>>{};
    final groupOrder = <String>[];
    for (final entry in _multiResults.entries) {
      for (final item in entry.value) {
        final key = '${item.title.trim()}|${(item.author ?? '').trim()}';
        if (!grouped.containsKey(key)) groupOrder.add(key);
        grouped[key] = [...(grouped[key] ?? []), item];
      }
    }
    for (final key in groupOrder) {
      final group = grouped[key]!;
      final first = group.first;
      out.add(_ResultTile(
        item: first,
        collected: group.any((i) => collectedKeys.contains('${i.sourceId}:${i.bookKey}')),
        alternates: group.length > 1 ? group.sublist(1) : null,
        sourceNames: {
          for (final i in group) i.sourceId: nameOf(i.sourceId)
        },
      ));
    }
    for (final entry in _multiErrors.entries) {
      out.add(Padding(
        padding: const EdgeInsets.only(left: 4, top: 4),
        child: Text(
          '${nameOf(entry.key)}：${entry.value}',
          style: TextStyle(
              fontSize: 12, color: Theme.of(context).colorScheme.error),
        ),
      ));
    }
    if (!_loading && _multiResults.isEmpty && _multiErrors.isEmpty) {
      out.add(const Padding(
        padding: EdgeInsets.all(24),
        child: Center(child: Text('所有書源都找不到相符的書')),
      ));
    }
    return out;
  }
}

class _ResultTile extends StatelessWidget {
  final SearchResultItem item;
  final bool collected;
  final List<SearchResultItem>? alternates;
  final Map<String, String>? sourceNames;
  const _ResultTile(
      {required this.item,
      this.collected = false,
      this.alternates,
      this.sourceNames});

  @override
  Widget build(BuildContext context) {
    final registry = context.read<SourceRegistry>();
    final source = registry.byId(item.sourceId);
    return Card(
      margin: const EdgeInsets.only(bottom: 8),
      child: InkWell(
        borderRadius: BorderRadius.circular(12),
        onTap: () => Navigator.of(context).push(MaterialPageRoute(
          builder: (_) => BookDetailPage(
            sourceId: item.sourceId,
            bookKey: item.bookKey,
            bookHint: Book(
              sourceId: item.sourceId,
              bookKey: item.bookKey,
              title: item.title,
              author: item.author,
              coverUrl: item.coverUrl,
              status: item.status,
              intro: item.intro,
            ),
          ),
        )),
        child: Padding(
          padding: const EdgeInsets.all(10),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              SizedBox(
                width: 56,
                height: 78,
                child: CoverImage(
                  url: item.coverUrl,
                  userAgent: source.userAgent,
                  baseUrl: source.baseUrl,
                  title: item.title,
                  author: item.author,
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      item.title,
                      style: Theme.of(context).textTheme.titleSmall,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                    const SizedBox(height: 4),
                    if (collected) ...[
                      const SizedBox(height: 2),
                      Text(
                        '★ 已收藏',
                        style: TextStyle(
                            fontSize: 12, color: Theme.of(context).colorScheme.primary),
                      ),
                    ],
                    if ((item.author ?? '').isNotEmpty)
                      Text(item.author!,
                          style: Theme.of(context).textTheme.bodySmall),
                    if (alternates != null && alternates!.isNotEmpty) ...[
                      const SizedBox(height: 4),
                      Wrap(
                        spacing: 6,
                        runSpacing: 6,
                        children: [
                          for (final alt in alternates!)
                            ActionChip(
                              label: Text(
                                  sourceNames?[alt.sourceId] ?? alt.sourceId),
                              onPressed: () => Navigator.of(context).push(
                                  MaterialPageRoute(
                                    builder: (_) => BookDetailPage(
                                      sourceId: alt.sourceId,
                                      bookKey: alt.bookKey,
                                      bookHint: Book(
                                        sourceId: alt.sourceId,
                                        bookKey: alt.bookKey,
                                        title: alt.title,
                                        author: alt.author,
                                        coverUrl: alt.coverUrl,
                                        status: alt.status,
                                        intro: alt.intro,
                                      ),
                                    ),
                                  )),
                            ),
                        ],
                      ),
                    ],
                    if (item.latestChapter != null) ...[
                      const SizedBox(height: 2),
                      Text(
                        '更新至：${item.latestChapter}',
                        style: TextStyle(
                            fontSize: 12, color: Theme.of(context).disabledColor),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ],
                    if (item.status != null && item.status!.isNotEmpty) ...[
                      const SizedBox(height: 2),
                      Text(
                        item.status!,
                        style: TextStyle(
                            fontSize: 12, color: Theme.of(context).disabledColor),
                      ),
                    ],
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
