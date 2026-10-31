import 'package:flutter/material.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:provider/provider.dart';

import '../models/custom_rule.dart';
import '../services/custom_source_store.dart';
import '../services/db.dart';
import '../services/http_service.dart';
import '../services/library_service.dart';
import '../sources/clean.dart';
import '../sources/custom_parse.dart';
import 'book_detail_page.dart';
import 'guards.dart';

/// 自訂書源（進階功能）：清單／新增／編輯／刪除
class CustomSourceListPage extends StatelessWidget {
  const CustomSourceListPage({super.key});

  Future<void> _add(BuildContext context) async {
    final ctrl = TextEditingController();
    final url = await showDialog<String>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('新增自訂書源'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text('貼上該站「書籍頁」或「目錄頁」的網址：\n'
                '（建立後，同一個網站的其他書也能直接開啟）'),
            const SizedBox(height: 8),
            TextField(
              controller: ctrl,
              autofocus: true,
              decoration: const InputDecoration(
                hintText: 'https://example.com/book/12345.htm',
                border: OutlineInputBorder(),
              ),
            ),
          ],
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(c), child: const Text('取消')),
          FilledButton(
              onPressed: () => Navigator.pop(c, ctrl.text.trim()),
              child: const Text('下一步')),
        ],
      ),
    );
    if (url == null || url.isEmpty || !context.mounted) return;
    await Navigator.of(context).push(MaterialPageRoute(
      builder: (_) => CustomSourceWizardPage(url: url),
    ));
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('自訂書源（進階）')),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: () => _add(context),
        icon: const Icon(Icons.add),
        label: const Text('新增'),
      ),
      body: Consumer<CustomSourceStore>(
        builder: (context, store, _) {
          if (store.rules.isEmpty) {
            return const Center(
              child: Padding(
                padding: EdgeInsets.all(24),
                child: Text(
                  '還沒有自訂書源。\n\n新增時 App 會實際抓取並測試「目錄＋章節內文」，'
                  '測試通過才能儲存，避免建立出抓不到內容的書源。',
                  textAlign: TextAlign.center,
                ),
              ),
            );
          }
          return ListView(
            padding: const EdgeInsets.all(8),
            children: [
              for (final r in store.rules)
                Card(
                  child: ListTile(
                    title: Text(r.name),
                    subtitle: Text('${r.host}\n${r.bookUrl}',
                        maxLines: 3, overflow: TextOverflow.ellipsis),
                    isThreeLine: true,
                    onTap: () => Navigator.of(context).push(MaterialPageRoute(
                      builder: (_) => BookDetailPage(
                        sourceId: 'custom:${r.id}',
                        bookKey: r.bookUrl,
                      ),
                    )),
                    trailing: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        IconButton(
                          tooltip: '編輯／重新測試',
                          icon: const Icon(Icons.edit, size: 20),
                          onPressed: () => Navigator.of(context)
                              .push(MaterialPageRoute(
                            builder: (_) => CustomSourceWizardPage(
                                url: r.bookUrl, existing: r),
                          )),
                        ),
                        IconButton(
                          tooltip: '刪除',
                          icon: const Icon(Icons.delete_outline, size: 20),
                          onPressed: () => _confirmDelete(context, r),
                        ),
                      ],
                    ),
                  ),
                ),
            ],
          );
        },
      ),
    );
  }

  /// 刪除書源：可一併清掉書架上的書與已下載內容，並清除該網域的通行 cookie
  Future<void> _confirmDelete(BuildContext context, CustomRule r) async {
    final store = context.read<CustomSourceStore>();
    final db = context.read<AppDatabase>();
    final library = context.read<LibraryService>();
    final http = context.read<HttpService>();
    final sourceId = 'custom:${r.id}';

    final count = await db.countBooksBySource(sourceId);
    var alsoPurge = count > 0;

    if (!context.mounted) return;
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => StatefulBuilder(
        builder: (c, setDlg) => AlertDialog(
          title: Text('刪除「${r.name}」？'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text('書源規則會被移除。'),
              if (count > 0)
                CheckboxListTile(
                  contentPadding: EdgeInsets.zero,
                  dense: true,
                  value: alsoPurge,
                  onChanged: (v) => setDlg(() => alsoPurge = v ?? false),
                  title: Text('同時刪除書架上的 $count 本書與已下載內容'),
                  subtitle: const Text('不勾選的話，書會留在書架上，但抓不到新章節。'),
                ),
            ],
          ),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(c, false),
                child: const Text('取消')),
            FilledButton(
                onPressed: () => Navigator.pop(c, true),
                child: const Text('刪除')),
          ],
        ),
      ),
    );
    if (ok != true) return;

    if (alsoPurge && count > 0) {
      await db.deleteBooksBySource(sourceId);
      await library.load();
    }
    await store.remove(r.id);

    http.clearHostCredentials(r.host);
    await _clearWebViewCookies(r.host);
  }

  Future<void> _clearWebViewCookies(String host) async {
    try {
      final cm = CookieManager.instance();
      final url = WebUri('https://$host/');
      for (final c in await cm.getCookies(url: url)) {
        await cm.deleteCookie(url: url, name: c.name);
      }
    } catch (_) {}
  }
}

/// 測試結果（每一章）
class _ChapterTest {
  final String title;
  final bool ok;
  final int chars;
  final String preview;
  final String? error;
  _ChapterTest(this.title, this.ok, this.chars, this.preview, this.error);
}

/// 精靈：偵測 → **實際抓 3 章測試** → 通過才可儲存
class CustomSourceWizardPage extends StatefulWidget {
  final String url;
  final CustomRule? existing;
  const CustomSourceWizardPage({super.key, required this.url, this.existing});

  @override
  State<CustomSourceWizardPage> createState() => _CustomSourceWizardPageState();
}

class _CustomSourceWizardPageState extends State<CustomSourceWizardPage> {
  final _nameCtrl = TextEditingController();
  final _urlCtrl = TextEditingController();
  final _linkCtrl = TextEditingController();
  final _contentCtrl = TextEditingController();
  final _nextCtrl = TextEditingController();

  bool _busy = false;
  String _log = '';
  String? _error;

  String _tocUrl = '';
  String _idRegex = '';
  String _tocTemplate = '';

  int _tocCount = 0;
  List<ChapterLink> _chapters = [];
  List<_ChapterTest> _tests = [];
  String? _title;
  String? _author;
  String? _cover;

  List<String> _offHosts = [];
  bool _allowOffHosts = false;

  bool get _canSave =>
      _tocCount >= 3 &&
      _tests.isNotEmpty &&
      _tests.every((t) => t.ok) &&
      _linkCtrl.text.trim().isNotEmpty &&
      _contentCtrl.text.trim().isNotEmpty;

  @override
  void initState() {
    super.initState();
    final e = widget.existing;
    _urlCtrl.text = (e != null && e.bookUrl.isNotEmpty) ? e.bookUrl : widget.url;
    if (e != null) {
      _nameCtrl.text = e.name;
      _linkCtrl.text = e.linkSel;
      _contentCtrl.text = e.contentSel;
      _nextCtrl.text = e.nextSel;
      _offHosts = List<String>.of(e.extraHosts);
      _allowOffHosts = e.extraHosts.isNotEmpty;
      _idRegex = e.idRegex;
      _tocTemplate = e.tocTemplate;
      _tocUrl = e.tocUrlSample;
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _detectAndTest();
    });
  }

  @override
  void dispose() {
    _nameCtrl.dispose();
    _urlCtrl.dispose();
    _linkCtrl.dispose();
    _contentCtrl.dispose();
    _nextCtrl.dispose();
    super.dispose();
  }

  String get _ruleHost =>
      normalizeHost(Uri.tryParse(_urlCtrl.text.trim())?.host ?? '');

  bool _hostAllowed(Uri u) {
    if (hostMatches(u, _ruleHost)) return true;
    if (_allowOffHosts && _offHosts.contains(u.host.toLowerCase())) return true;
    return false;
  }

  /// 從書本網址與目錄網址推導 key 規則（讓同站其他書也能找到目錄）
  void _deriveMapping(String bookUrl, String tocUrl) {
    if (bookUrl == tocUrl) {
      _idRegex = '';
      _tocTemplate = '';
      return;
    }
    final b = Uri.tryParse(bookUrl);
    final t = Uri.tryParse(tocUrl);
    if (b == null || t == null || b.path.isEmpty || t.path.isEmpty) return;
    final tokens = RegExp(r'[0-9A-Za-z]{2,}').allMatches(b.path).toList();
    for (final cand in tokens.reversed) {
      final id = cand.group(0)!;
      if (!t.path.contains(id)) continue;
      final before = b.path.substring(0, cand.start);
      final after = b.path.substring(cand.end);
      final idPat =
          RegExp(r'^[0-9]+$').hasMatch(id) ? r'(\d+)' : r'([0-9A-Za-z_-]+)';
      _idRegex = '^${RegExp.escape(before)}$idPat${RegExp.escape(after)}\$';
      _tocTemplate =
          '${t.scheme}://${t.host}${t.path.replaceFirst(id, '{key}')}';
      return;
    }
  }

  Future<void> _detectAndTest() async {
    final url = _urlCtrl.text.trim();
    if (url.isEmpty) return;
    final http = context.read<HttpService>();
    setState(() {
      _busy = true;
      _error = null;
      _log = '讀取頁面…';
      _tocCount = 0;
      _chapters = [];
      _tests = [];
    });
    try {
      var pageUrl = url;
      var doc = parseHtml(await guarded(context, () => fetchAny(pageUrl, http)));
      setState(() {
        _title = guessTitle(doc);
        _author = guessAuthor(doc);
        _cover = guessCover(doc, url);
        _log = '找出章節列表…';
      });

      var linkSel = _linkCtrl.text.trim().isEmpty
          ? guessLinkSelector(doc)
          : _linkCtrl.text.trim();
      var tocUrl = pageUrl;

      // 書本頁常常只有最新章節 → 跟隨目錄連結
      if (linkSel == null || linkSel.isEmpty) {
        final followed = findTocUrl(doc, pageUrl);
        if (followed != null && mounted) {
          setState(() => _log = '跟隨目錄連結…');
          final doc2 =
              parseHtml(await guarded(context, () => fetchAny(followed, http)));
          final sel2 = guessLinkSelector(doc2);
          if (sel2 != null && sel2.isNotEmpty) {
            doc = doc2;
            pageUrl = followed;
            tocUrl = followed;
            linkSel = sel2;
            _title = guessTitle(doc2);
          }
        }
      }

      if (linkSel == null || linkSel.isEmpty) {
        setState(() => _error =
            '這個頁面找不到章節列表，也找不到「目錄／章節列表」的連結。\n請改貼該書「目錄頁」的網址。');
        return;
      }
      _linkCtrl.text = linkSel;
      _deriveMapping(url, tocUrl);
      _tocUrl = tocUrl;

      final offHosts = offHostChapterHosts(doc, linkSel, pageUrl,
          allowHost: (u) => hostMatches(u, _ruleHost));
      final chapters = fixChapterOrder(collectChapterLinks(doc, linkSel, pageUrl,
          allowHost: _hostAllowed));
      setState(() {
        _offHosts = offHosts;
        _chapters = chapters;
        _tocCount = chapters.length;
      });

      if (chapters.isEmpty) {
        setState(() => _error = offHosts.isEmpty
            ? '選擇器「$linkSel」抓不到章節連結，請換一個。'
            : '章節都在其他網域（${offHosts.join('、')}），請開啟「允許其他網域的章節」。');
        return;
      }

      // 內文選擇器：用「中間那一章」偵測（第一章常有不同版型）
      if (!mounted) return;
      final probe = chapters[chapters.length ~/ 2];
      setState(() => _log = '從「${probe.title}」找出內文區塊…');
      final probeDoc =
          parseHtml(await guarded(context, () => fetchAny(probe.url, http)));
      var contentSel = _contentCtrl.text.trim().isEmpty
          ? guessContentSelector(probeDoc)
          : _contentCtrl.text.trim();
      if (contentSel == null || contentSel.isEmpty) {
        setState(() => _error = '目錄抓到了（$_tocCount 章），但章節頁找不到內文區塊。\n'
            '請手動填「內文選擇器」後按「重新測試」。');
        return;
      }
      _contentCtrl.text = contentSel;

      await _runChapterTests(http);
      if (_nameCtrl.text.trim().isEmpty && _title != null) {
        _nameCtrl.text = _title!;
      }
    } catch (e) {
      setState(() => _error = e is FormatException ? e.message : errMsg(e));
    } finally {
      if (mounted) {
        setState(() {
          _busy = false;
          _log = '';
        });
      }
    }
  }

  /// 實際抓「第 1 / 中間 / 最後」三章，驗證真的讀得到內文
  Future<void> _runChapterTests(HttpService http) async {
    final n = _chapters.length;
    if (n == 0) return;
    final idxs = <int>{0, n ~/ 2, n - 1}.where((i) => i >= 0 && i < n).toList()
      ..sort();
    final results = <_ChapterTest>[];
    for (final i in idxs) {
      final ch = _chapters[i];
      if (!mounted) return;
      setState(() => _log = '測試第 ${i + 1}/$n 章：${ch.title}');
      try {
        final doc =
            parseHtml(await guarded(context, () => fetchAny(ch.url, http)));
        final html = contentHtml(doc, _contentCtrl.text.trim()) ?? '';
        final paras = cleanParagraphs(html);
        final text = paras.join(' ');
        results.add(_ChapterTest(
          ch.title,
          paras.isNotEmpty && text.length >= 60,
          text.length,
          text.length > 80 ? '${text.substring(0, 80)}…' : text,
          paras.isEmpty ? '抓不到內容' : (text.length < 60 ? '內容太短（可能抓錯區塊）' : null),
        ));
      } catch (e) {
        results.add(_ChapterTest(ch.title, false, 0, '', errMsg(e)));
      }
    }
    if (mounted) setState(() => _tests = results);
  }

  Future<void> _retest() async {
    final http = context.read<HttpService>();
    setState(() {
      _busy = true;
      _error = null;
      _tests = [];
    });
    try {
      // 用目前的選擇器重抓目錄
      final url = _tocUrl.isNotEmpty ? _tocUrl : _urlCtrl.text.trim();
      final doc = parseHtml(await guarded(context, () => fetchAny(url, http)));
      final chapters = fixChapterOrder(collectChapterLinks(
          doc, _linkCtrl.text.trim(), url,
          allowHost: _hostAllowed));
      setState(() {
        _chapters = chapters;
        _tocCount = chapters.length;
      });
      await _runChapterTests(http);
    } catch (e) {
      setState(() => _error = e is FormatException ? e.message : errMsg(e));
    } finally {
      if (mounted) {
        setState(() {
          _busy = false;
          _log = '';
        });
      }
    }
  }

  Future<void> _save() async {
    final url = _urlCtrl.text.trim();
    final link = _linkCtrl.text.trim();
    final content = _contentCtrl.text.trim();
    if (url.isEmpty || link.isEmpty || content.isEmpty) {
      setState(() => _error = '網址、章節選擇器、內文選擇器都要填。');
      return;
    }
    final host = normalizeHost(Uri.tryParse(url)?.host ?? '');
    if (host.isEmpty) {
      setState(() => _error = '網址看起來不對，請貼完整網址（含 https://）。');
      return;
    }
    final rule = CustomRule(
      id: widget.existing?.id ?? DateTime.now().millisecondsSinceEpoch.toString(),
      name: _nameCtrl.text.trim().isEmpty ? host : _nameCtrl.text.trim(),
      host: host,
      bookUrl: url,
      linkSel: link,
      contentSel: content,
      nextSel: _nextCtrl.text.trim(),
      extraHosts: _allowOffHosts ? _offHosts : const <String>[],
      tocUrlSample: _tocUrl == url ? '' : _tocUrl,
      tocTemplate: _tocTemplate,
      idRegex: _idRegex,
    );
    await context.read<CustomSourceStore>().upsert(rule);
    if (mounted) Navigator.of(context).pop(rule);
  }

  @override
  Widget build(BuildContext context) {
    final passed = _tests.isNotEmpty && _tests.every((t) => t.ok);
    return Scaffold(
      appBar: AppBar(
        title: Text(widget.existing == null ? '新增自訂書源' : '編輯自訂書源'),
        actions: [
          TextButton(
            onPressed: (_busy || !_canSave) ? null : _save,
            child: const Text('儲存'),
          ),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.all(12),
        children: [
          Text(
            '新增時會實際抓取目錄與 3 個章節的內文做測試；**測試全部通過才能儲存**，'
            '這樣可以避免建立出「看得到目錄卻讀不到內容」的書源。',
            style: Theme.of(context).textTheme.bodySmall,
          ),
          const SizedBox(height: 10),
          TextField(
            controller: _urlCtrl,
            decoration: const InputDecoration(
              labelText: '書籍頁／目錄頁網址',
              border: OutlineInputBorder(),
              isDense: true,
            ),
          ),
          const SizedBox(height: 8),
          TextField(
            controller: _nameCtrl,
            decoration: const InputDecoration(
              labelText: '書源名稱',
              border: OutlineInputBorder(),
              isDense: true,
            ),
          ),
          const SizedBox(height: 8),
          Row(
            children: [
              Expanded(
                child: OutlinedButton.icon(
                  onPressed: _busy ? null : _detectAndTest,
                  icon: const Icon(Icons.auto_fix_high, size: 18),
                  label: const Text('偵測＋測試'),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: OutlinedButton.icon(
                  onPressed: _busy ? null : _retest,
                  icon: const Icon(Icons.refresh, size: 18),
                  label: const Text('重新測試'),
                ),
              ),
            ],
          ),
          if (_busy) ...[
            const SizedBox(height: 12),
            Row(children: [
              const SizedBox(
                  width: 16,
                  height: 16,
                  child: CircularProgressIndicator(strokeWidth: 2)),
              const SizedBox(width: 8),
              Flexible(
                  child: Text(_log, style: Theme.of(context).textTheme.bodySmall)),
            ]),
          ],
          if (_error != null) ...[
            const SizedBox(height: 12),
            Container(
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: Theme.of(context).colorScheme.errorContainer,
                borderRadius: BorderRadius.circular(8),
              ),
              child: Text(_error!,
                  style: TextStyle(
                      color: Theme.of(context).colorScheme.onErrorContainer)),
            ),
          ],
          const SizedBox(height: 12),
          TextField(
            controller: _linkCtrl,
            decoration: const InputDecoration(
              labelText: '章節連結選擇器（CSS）',
              hintText: '#chapter-list a',
              border: OutlineInputBorder(),
              isDense: true,
            ),
          ),
          const SizedBox(height: 8),
          TextField(
            controller: _contentCtrl,
            decoration: const InputDecoration(
              labelText: '內文選擇器（CSS）',
              hintText: 'div.content',
              border: OutlineInputBorder(),
              isDense: true,
            ),
          ),
          const SizedBox(height: 8),
          TextField(
            controller: _nextCtrl,
            decoration: const InputDecoration(
              labelText: '目錄「下一頁」選擇器（可留空）',
              border: OutlineInputBorder(),
              isDense: true,
            ),
          ),
          if (_offHosts.isNotEmpty)
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              dense: true,
              value: _allowOffHosts,
              onChanged: (v) {
                setState(() => _allowOffHosts = v);
                _retest();
              },
              title: const Text('允許其他網域的章節'),
              subtitle: Text('偵測到章節位於：${_offHosts.join('、')}\n'
                  '關閉時只收錄「$_ruleHost」的章節（較安全）。'),
            ),
          const SizedBox(height: 12),
          if (_title != null)
            Card(
              child: ListTile(
                dense: true,
                title: Text(_title!),
                subtitle: Text([
                  if (_author != null) '作者：$_author',
                  if (_cover != null) '封面：已偵測到',
                  if (_tocUrl.isNotEmpty && _tocUrl != _urlCtrl.text.trim())
                    '目錄頁：$_tocUrl',
                  if (_tocTemplate.isNotEmpty) '同站其他書會用：$_tocTemplate',
                ].join('\n')),
              ),
            ),
          if (_tocCount > 0) ...[
            const SizedBox(height: 4),
            Card(
              child: Padding(
                padding: const EdgeInsets.all(10),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('目錄：抓到 $_tocCount 章',
                        style: Theme.of(context).textTheme.titleSmall),
                    const SizedBox(height: 4),
                    for (final c in _chapters.take(5))
                      Text('・${c.title}',
                          maxLines: 1, overflow: TextOverflow.ellipsis),
                    if (_tocCount > 5)
                      Text('…（其餘 ${_tocCount - 5} 章）',
                          style: Theme.of(context).textTheme.bodySmall),
                  ],
                ),
              ),
            ),
          ],
          if (_tests.isNotEmpty) ...[
            const SizedBox(height: 4),
            Card(
              color: passed
                  ? Theme.of(context).colorScheme.secondaryContainer
                  : Theme.of(context).colorScheme.errorContainer,
              child: Padding(
                padding: const EdgeInsets.all(10),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      passed
                          ? '內文測試：${_tests.where((t) => t.ok).length}/${_tests.length} 章通過 ✓ 可以儲存'
                          : '內文測試未通過（${_tests.where((t) => t.ok).length}/${_tests.length}）：請調整內文選擇器後按「重新測試」',
                      style: Theme.of(context).textTheme.titleSmall,
                    ),
                    const SizedBox(height: 6),
                    for (final t in _tests)
                      Padding(
                        padding: const EdgeInsets.only(bottom: 4),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text('${t.ok ? '✓' : '✗'} ${t.title}（${t.chars} 字）'
                                '${t.error != null ? ' — ${t.error}' : ''}',
                                style: Theme.of(context).textTheme.bodySmall),
                            if (t.preview.isNotEmpty)
                              Text(t.preview,
                                  maxLines: 2,
                                  overflow: TextOverflow.ellipsis,
                                  style: Theme.of(context).textTheme.bodySmall),
                          ],
                        ),
                      ),
                  ],
                ),
              ),
            ),
          ],
          const SizedBox(height: 24),
        ],
      ),
    );
  }
}
