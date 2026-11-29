import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../l10n/strings.dart';
import '../models/models.dart';
import '../services/cover_service.dart';
import '../services/http_service.dart';
import '../services/library_service.dart';
import '../sources/novel_source.dart';
import '../sources/source_registry.dart';
import 'widgets.dart';

/// 由目前 context 組出封面服務（書架／詳情頁／封面面板共用）
CoverService coverServiceOf(BuildContext context) => CoverService(
      http: context.read<HttpService>(),
      registry: context.read<SourceRegistry>(),
      library: context.read<LibraryService>(),
    );

/// 打開「更換封面」面板（搜尋其他書源／貼網址／從相簿／刪除）
Future<void> showCoverSheet(BuildContext context, Book book) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    showDragHandle: true,
    builder: (_) => FractionallySizedBox(
      heightFactor: 0.88,
      child: CoverSheet(book: book),
    ),
  );
}

class CoverSheet extends StatefulWidget {
  final Book book;
  const CoverSheet({super.key, required this.book});

  @override
  State<CoverSheet> createState() => _CoverSheetState();
}

class _CoverSheetState extends State<CoverSheet> {
  List<CoverCandidate>? _candidates;
  bool _searching = false;
  bool _busy = false;
  String? _note;

  Book get _book => widget.book;

  NovelSource get _source =>
      context.read<SourceRegistry>().byId(_book.sourceId);

  Future<void> _search() async {
    final svc = coverServiceOf(context);
    setState(() {
      _searching = true;
      _candidates = null;
      _note = null;
    });
    try {
      final list = await svc.candidates(_book, maxSources: 4);
      if (!mounted) return;
      setState(() {
        _candidates = list;
        _note = list.isEmpty ? S.coverNoResult : null;
      });
    } catch (e) {
      if (mounted) setState(() => _note = '搜尋失敗：$e');
    } finally {
      if (mounted) setState(() => _searching = false);
    }
  }

  Future<void> _applyUrl(String url) async {
    final svc = coverServiceOf(context);
    final messenger = ScaffoldMessenger.of(context);
    final navigator = Navigator.of(context);
    setState(() {
      _busy = true;
      _note = null;
    });
    final ok = await svc.applyCover(_book, url);
    if (!mounted) return;
    if (!ok) {
      setState(() {
        _busy = false;
        _note = S.coverNeedShelf;
      });
      return;
    }
    navigator.pop();
    messenger.showSnackBar(const SnackBar(content: Text(S.coverApplied)));
  }

  Future<void> _pasteUrl() async {
    final ctrl = TextEditingController(
        text: (_book.coverUrl ?? '').startsWith('http') ? _book.coverUrl : '');
    // 先把服務解析好（await 之後不再碰 context）
    final svc = coverServiceOf(context);
    try {
      final input = await showDialog<String>(
        context: context,
        builder: (c) => AlertDialog(
          title: const Text(S.coverPasteUrl),
          content: TextField(
            controller: ctrl,
            autofocus: true,
            keyboardType: TextInputType.url,
            decoration: const InputDecoration(
              hintText: 'https://…',
              border: OutlineInputBorder(),
              isDense: true,
            ),
          ),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(c),
                child: const Text(S.cancel)),
            FilledButton(
                onPressed: () => Navigator.pop(c, ctrl.text),
                child: const Text(S.ok)),
          ],
        ),
      );
      if (input == null) return;
      var url = input.trim();
      if (url.startsWith('//')) url = 'https:$url';
      if (!url.startsWith('http')) {
        if (mounted) setState(() => _note = S.coverInvalidUrl);
        return;
      }
      // 先確認抓得到圖，避免把壞網址寫進書架
      setState(() {
        _busy = true;
        _note = null;
      });
      final ok = await svc.probeImage(url);
      if (!mounted) return;
      if (!ok) {
        setState(() {
          _busy = false;
          _note = S.coverBadImage;
        });
        return;
      }
      await _applyUrl(url);
    } finally {
      ctrl.dispose();
    }
  }

  Future<void> _pickLocal() async {
    final id = _book.id;
    if (id == null) {
      setState(() => _note = S.coverNeedShelf);
      return;
    }
    setState(() {
      _busy = true;
      _note = null;
    });
    try {
      final picked = await FilePicker.pickFile(
        dialogTitle: S.coverPickLocal,
        type: FileType.image,
      );
      if (picked == null) return;
      final bytes = await picked.readAsBytes();
      if (!mounted) return;
      if (bytes.isEmpty) {
        setState(() => _note = S.coverNotImage);
        return;
      }
      if (bytes.length > 5 * 1024 * 1024) {
        setState(() => _note = S.coverImageTooBig);
        return;
      }
      if (!CoverService.looksLikeImage(bytes)) {
        setState(() => _note = S.coverNotImage);
        return;
      }
      final name = await CoverDiskCache.saveLocal(id, bytes);
      await _applyUrl('${CoverDiskCache.localPrefix}$name');
    } catch (e) {
      if (mounted) setState(() => _note = '選圖失敗：$e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _delete() async {
    final svc = coverServiceOf(context);
    final messenger = ScaffoldMessenger.of(context);
    final navigator = Navigator.of(context);
    setState(() => _busy = true);
    await svc.removeCover(_book);
    if (!mounted) return;
    navigator.pop();
    messenger.showSnackBar(const SnackBar(content: Text(S.coverDeleted)));
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final hasCover = (_book.coverUrl ?? '').isNotEmpty;

    return SafeArea(
      top: false,
      child: ListView(
        padding: const EdgeInsets.fromLTRB(16, 4, 16, 24),
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              ClipRRect(
                borderRadius: BorderRadius.circular(8),
                child: SizedBox(
                  width: 104,
                  height: 146,
                  child: CoverImage(
                    url: _book.coverUrl,
                    userAgent: _source.userAgent,
                    baseUrl: _source.baseUrl,
                    title: _book.title,
                    author: _book.author,
                  ),
                ),
              ),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(_book.title,
                        style: theme.textTheme.titleMedium,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis),
                    const SizedBox(height: 4),
                    Text(_book.author ?? S.unknownAuthor,
                        style: theme.textTheme.bodySmall),
                    const SizedBox(height: 8),
                    Text(
                      hasCover ? '目前封面' : S.coverNone,
                      style: theme.textTheme.bodySmall,
                    ),
                  ],
                ),
              ),
            ],
          ),
          if (_busy) const LinearProgressIndicator(minHeight: 2),
          if (_note != null)
            Padding(
              padding: const EdgeInsets.only(top: 10),
              child: Text(_note!,
                  style: TextStyle(color: theme.colorScheme.error, fontSize: 13)),
            ),
          if (_searching)
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 16),
              child: Row(
                children: [
                  SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(strokeWidth: 2)),
                  SizedBox(width: 10),
                  Text(S.coverSearching),
                ],
              ),
            ),
          const SizedBox(height: 8),
          ListTile(
            contentPadding: EdgeInsets.zero,
            leading: const Icon(Icons.auto_awesome),
            title: const Text(S.coverAutoSearch),
            subtitle: const Text(S.coverAutoSearchHint),
            enabled: !_busy && !_searching,
            onTap: _search,
          ),
          if (_candidates != null && _candidates!.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: GridView.builder(
                shrinkWrap: true,
                physics: const NeverScrollableScrollPhysics(),
                gridDelegate:
                    const SliverGridDelegateWithMaxCrossAxisExtent(
                  maxCrossAxisExtent: 106,
                  childAspectRatio: 0.58,
                  crossAxisSpacing: 8,
                  mainAxisSpacing: 8,
                ),
                itemCount: _candidates!.length,
                itemBuilder: (context, i) {
                  final c = _candidates![i];
                  return InkWell(
                    borderRadius: BorderRadius.circular(6),
                    onTap: _busy ? null : () => _applyUrl(c.url),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Expanded(
                          child: ClipRRect(
                            borderRadius: BorderRadius.circular(6),
                            child: CoverImage(
                              url: c.url,
                              userAgent: c.userAgent,
                              title: c.title,
                              author: c.author,
                            ),
                          ),
                        ),
                        const SizedBox(height: 3),
                        Text(
                          c.sourceName,
                          style: TextStyle(
                              fontSize: 11, color: theme.disabledColor),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ],
                    ),
                  );
                },
              ),
            ),
          ListTile(
            contentPadding: EdgeInsets.zero,
            leading: const Icon(Icons.link),
            title: const Text(S.coverPasteUrl),
            enabled: !_busy,
            onTap: _pasteUrl,
          ),
          ListTile(
            contentPadding: EdgeInsets.zero,
            leading: const Icon(Icons.photo_library_outlined),
            title: const Text(S.coverPickLocal),
            enabled: !_busy,
            onTap: _pickLocal,
          ),
          if (hasCover)
            ListTile(
              contentPadding: EdgeInsets.zero,
              leading: Icon(Icons.delete_outline,
                  color: theme.colorScheme.error),
              title: Text(S.coverDelete,
                  style: TextStyle(color: theme.colorScheme.error)),
              enabled: !_busy,
              onTap: _delete,
            ),
        ],
      ),
    );
  }
}
