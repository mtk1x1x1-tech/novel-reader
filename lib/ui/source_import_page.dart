import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import '../models/custom_rule.dart';
import '../models/source_def.dart';
import '../services/custom_source_store.dart';
import '../services/http_service.dart';
import '../services/source_def_store.dart';
import '../sources/custom_parse.dart';
import '../sources/declarative_source.dart';
import 'guards.dart';
import 'source_format_help_page.dart';

/// 書源設定檔的匯入／匯出（設定 → 進階 → 書源管理 → 匯入設定檔）
///
/// - 匯入：貼上 JSON 或給一個網址；有 `sampleBookUrl` 時會**實際抓 3 章測試**，
///   通過才建議匯入（也可選擇略過測試）。
/// - 匯出：把「已匯入的書源」或「自訂書源」轉成設定檔 JSON，方便備份或回報問題。
class SourceImportPage extends StatefulWidget {
  const SourceImportPage({super.key});

  @override
  State<SourceImportPage> createState() => _SourceImportPageState();
}

class _SourceImportPageState extends State<SourceImportPage> {
  final _inputCtrl = TextEditingController();
  bool _busy = false;
  String _log = '';
  String? _error;

  SourcePack? _pack;
  final Map<String, List<String>> _testErrors = {};
  bool _allowUntested = false;

  @override
  void dispose() {
    _inputCtrl.dispose();
    super.dispose();
  }

  Future<void> _parseAndTest() async {
    final raw = _inputCtrl.text.trim();
    if (raw.isEmpty) return;
    final http = context.read<HttpService>();
    setState(() {
      _busy = true;
      _error = null;
      _pack = null;
      _testErrors.clear();
      _log = raw.startsWith('http') ? '下載設定檔…' : '解析設定檔…';
    });
    try {
      var text = raw;
      if (raw.startsWith('http')) {
        text = await guarded(context, () => fetchAny(raw, http));
      }
      final pack = SourcePack.parse(jsonDecode(text));
      if (!mounted) return;
      setState(() {
        _pack = pack;
        _log = '測試 ${pack.sources.length} 個書源…';
      });

      for (final def in pack.sources) {
        if (!mounted) return;
        setState(() => _log = '測試「${def.name}」…');
        final errs = await _testDef(def, http);
        if (!mounted) return;
        _testErrors[def.id] = errs;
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

  /// 實測：書名 → 目錄 → 3 章內文。回傳錯誤清單（空 = 通過）
  Future<List<String>> _testDef(SourceDef def, HttpService http) async {
    final errs = <String>[];
    final sample = def.sampleBookUrl.trim();
    if (sample.isEmpty) return errs; // 沒有樣本網址 → 無法測試
    final src = DeclarativeSource(def, http);
    try {
      if (!mounted) return errs;
      final book = await guarded(context, () => src.bookDetail(sample));
      if (book.title.trim().isEmpty || book.title == '(未命名)') {
        errs.add('讀不到書名');
      }
      if (!mounted) return errs;
      final toc = await guarded(context, () => src.loadToc(sample));
      if (toc.length < 3) {
        errs.add('目錄只抓到 ${toc.length} 章');
        return errs;
      }
      final idxs = <int>{0, toc.length ~/ 2, toc.length - 1}.toList()..sort();
      for (final i in idxs) {
        if (!mounted) return errs;
        final c =
            await guarded(context, () => src.chapterContent(sample, toc[i].url));
        final len = c.paragraphs.join('').length;
        if (len < 60) errs.add('「${toc[i].title}」內文只有 $len 字');
      }
    } catch (e) {
      errs.add(errMsg(e));
    }
    return errs;
  }

  Future<void> _import() async {
    final pack = _pack;
    if (pack == null) return;
    final store = context.read<SourceDefStore>();
    final failed = pack.sources
        .where((d) => (_testErrors[d.id] ?? const []).isNotEmpty)
        .toList();
    if (failed.isNotEmpty && !_allowUntested) return;
    for (final def in pack.sources) {
      await store.upsert(def);
    }
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content:
            Text('已匯入 ${pack.sources.length} 個書源，可到「探索」的書源選單選用'),
      ));
      Navigator.of(context).pop();
    }
  }

  /// 把自訂書源轉成設定檔（方便備份／回報）
  SourceDef _ruleToDef(CustomRule r) => SourceDef(
        id: 'c${r.id}',
        name: r.name,
        hosts: [r.host, ...r.extraHosts],
        bookUrlPattern: r.idRegex,
        tocUrlTemplate: r.tocTemplate,
        chapterListSelector: r.linkSel,
        contentSelector: r.contentSel,
        nextPageSelector: r.nextSel,
        sampleBookUrl: r.bookUrl,
        notes: '由自訂書源轉出',
      );

  void _showExport(Object json, String title) {
    final text = const JsonEncoder.withIndent('  ').convert(json);
    showDialog<void>(
      context: context,
      builder: (c) => AlertDialog(
        title: Text(title),
        content: SizedBox(
          width: double.maxFinite,
          child: SingleChildScrollView(
            child: SelectableText(text, style: const TextStyle(fontSize: 11)),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () {
              Clipboard.setData(ClipboardData(text: text));
              Navigator.pop(c);
              ScaffoldMessenger.of(context).showSnackBar(
                const SnackBar(content: Text('已複製設定檔')),
              );
            },
            child: const Text('複製'),
          ),
          TextButton(
              onPressed: () => Navigator.pop(c), child: const Text('關閉')),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final defStore = context.watch<SourceDefStore>();
    final customStore = context.watch<CustomSourceStore>();
    final failedCount = _pack == null
        ? 0
        : _pack!.sources
            .where((d) => (_testErrors[d.id] ?? const []).isNotEmpty)
            .length;

    return Scaffold(
      appBar: AppBar(title: const Text('書源設定檔')),
      body: ListView(
        padding: const EdgeInsets.all(12),
        children: [
          Text(
            '設定檔是資料驅動的書源定義（格式 novel-source/1）。\n'
            '貼上 JSON 或設定檔網址，App 會實際抓取並測試 3 章內文，通過就能直接使用。',
            style: Theme.of(context).textTheme.bodySmall,
          ),
          const SizedBox(height: 10),
          TextField(
            controller: _inputCtrl,
            maxLines: 6,
            minLines: 3,
            decoration: const InputDecoration(
              hintText: '貼上 { "format": "novel-source/1", ... }\n'
                  '或 https://.../mysite.json',
              border: OutlineInputBorder(),
            ),
          ),
          const SizedBox(height: 8),
          Row(
            children: [
              Expanded(
                child: FilledButton.icon(
                  onPressed: _busy ? null : _parseAndTest,
                  icon: const Icon(Icons.science_outlined, size: 18),
                  label: const Text('解析並測試'),
                ),
              ),
              const SizedBox(width: 8),
              OutlinedButton.icon(
                onPressed: _busy
                    ? null
                    : () => Navigator.of(context).push(MaterialPageRoute(
                          builder: (_) => const SourceFormatHelpPage(),
                        )),
                icon: const Icon(Icons.help_outline, size: 18),
                label: const Text('格式說明／給 AI'),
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
                  child:
                      Text(_log, style: Theme.of(context).textTheme.bodySmall)),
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
          if (_pack != null) ...[
            const SizedBox(height: 12),
            Card(
              child: Padding(
                padding: const EdgeInsets.all(10),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('測試結果',
                        style: Theme.of(context).textTheme.titleSmall),
                    const SizedBox(height: 6),
                    for (final def in _pack!.sources)
                      Builder(builder: (context) {
                        final errs = _testErrors[def.id] ?? const <String>[];
                        final noSample = def.sampleBookUrl.trim().isEmpty;
                        final ok = errs.isEmpty && !noSample;
                        return Padding(
                          padding: const EdgeInsets.only(bottom: 6),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                '${ok ? '✓' : (noSample ? '－' : '✗')} ${def.name}'
                                '${noSample ? '（沒有 sampleBookUrl，未測試）' : ''}',
                                style: Theme.of(context).textTheme.bodyMedium,
                              ),
                              for (final e in errs)
                                Text('　• $e',
                                    style:
                                        Theme.of(context).textTheme.bodySmall),
                            ],
                          ),
                        );
                      }),
                    if (failedCount > 0)
                      CheckboxListTile(
                        contentPadding: EdgeInsets.zero,
                        dense: true,
                        value: _allowUntested,
                        onChanged: (v) =>
                            setState(() => _allowUntested = v ?? false),
                        title: Text('仍要匯入沒通過測試的 $failedCount 個書源'),
                      ),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 8),
            FilledButton.icon(
              onPressed: (failedCount > 0 && !_allowUntested) ? null : _import,
              icon: const Icon(Icons.download_done, size: 18),
              label: Text('匯入 ${_pack!.sources.length} 個書源'),
            ),
          ],
          const Divider(height: 32),
          Text('匯出／備份', style: Theme.of(context).textTheme.titleSmall),
          const SizedBox(height: 4),
          Text('把目前的書源轉成設定檔（可備份，或貼給開發者修正）。',
              style: Theme.of(context).textTheme.bodySmall),
          const SizedBox(height: 6),
          if (defStore.defs.isEmpty && customStore.rules.isEmpty)
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 8),
              child: Text('（還沒有可匯出的書源）'),
            ),
          for (final d in defStore.defs)
            ListTile(
              dense: true,
              leading: const Icon(Icons.file_download_outlined),
              title: Text('${d.name}（已匯入）'),
              subtitle: Text(d.id),
              trailing: const Icon(Icons.ios_share, size: 18),
              onTap: () =>
                  _showExport(SourcePack([d]).toJson(), '${d.name} 設定檔'),
            ),
          for (final r in customStore.rules)
            ListTile(
              dense: true,
              leading: const Icon(Icons.extension_outlined),
              title: Text('${r.name}（自訂書源）'),
              subtitle: Text(r.host),
              trailing: const Icon(Icons.ios_share, size: 18),
              onTap: () => _showExport(
                  SourcePack([_ruleToDef(r)]).toJson(), '${r.name} 設定檔'),
            ),
          const SizedBox(height: 24),
        ],
      ),
    );
  }
}
