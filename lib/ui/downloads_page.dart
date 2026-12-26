import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../l10n/strings.dart';
import '../models/models.dart';
import '../services/cf_solver.dart';
import '../services/db.dart';
import '../services/download_manager.dart';
import '../services/http_service.dart';
import '../services/library_service.dart';
import '../sources/source_registry.dart';
import 'book_detail_page.dart';
import 'widgets.dart';

/// 下載管理：所有書的下載狀態、暫停/續傳/取消/CF 驗證
class DownloadsPage extends StatelessWidget {
  const DownloadsPage({super.key});

  @override
  Widget build(BuildContext context) {
    final downloads = context.watch<DownloadManager>();
    final states = downloads.states;

    if (states.isEmpty) {
      return Center(
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(Icons.download_done_outlined,
                size: 72, color: Theme.of(context).disabledColor),
            const SizedBox(height: 16),
            Text(S.downloadsEmpty, style: Theme.of(context).textTheme.titleMedium),
            const SizedBox(height: 8),
            Text(S.downloadsEmptyHint,
                style: Theme.of(context).textTheme.bodySmall),
          ],
        ),
      );
    }

    return ListView(
      padding: const EdgeInsets.all(12),
      children: [
        _OfflineSummary(db: context.read<AppDatabase>()),
        for (final entry in states.entries)
          _DownloadCard(bookId: entry.key, state: entry.value),
      ],
    );
  }
}

/// 離線容量總覽：已下載內容總佔用（清除保留目錄／進度／書籤）
class _OfflineSummary extends StatelessWidget {
  final AppDatabase db;
  const _OfflineSummary({required this.db});

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<OfflineUsage>(
      future: db.offlineUsage(),
      builder: (c, snap) {
        final usage = snap.data;
        return Card(
          margin: const EdgeInsets.only(bottom: 8),
          child: Padding(
            padding: const EdgeInsets.all(12),
            child: Row(
              children: [
                const Icon(Icons.storage_outlined),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    usage == null
                        ? '正在計算離線容量…'
                        : '離線容量：${usage.human}（${usage.chapters} 章、${usage.books} 本）',
                    style: Theme.of(context).textTheme.titleSmall,
                  ),
                ),
                if (usage != null && usage.bytes > 0)
                  TextButton(
                    onPressed: () async {
                      final ok = await confirmDialog(
                        context,
                        title: '清除所有已下載內容？',
                        message: '已下載章節共佔 ${usage.human}。\n'
                            '清除後只保留目錄、閱讀進度與書籤，下次打開章節時重新下載。\n'
                            '確定要清除嗎？',
                        confirmLabel: '清除',
                      );
                      if (ok == true) {
                        final n = await db.clearAllDownloadedChapters();
                        if (context.mounted) {
                          ScaffoldMessenger.of(context).showSnackBar(
                              SnackBar(
                                  content: Text('已清除 $n 章下載內容（進度與書籤保留）')));
                        }
                      }
                    },
                    child: const Text('清除全部'),
                  ),
              ],
            ),
          ),
        );
      },
    );
  }
}

class _DownloadCard extends StatelessWidget {
  final int bookId;
  final DownloadState state;
  const _DownloadCard({required this.bookId, required this.state});

  @override
  Widget build(BuildContext context) {
    final library = context.watch<LibraryService>();
    final downloads = context.watch<DownloadManager>();
    final book = library.books.where((b) => b.id == bookId).firstOrNull;
    final title = book?.title ?? S.downloadBookLabel(bookId);

    return Card(
      margin: const EdgeInsets.only(bottom: 8),
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  child: InkWell(
                    onTap: book == null
                        ? null
                        : () => Navigator.of(context).push(MaterialPageRoute(
                              builder: (_) => BookDetailPage(bookId: book.id),
                            )),
                    child: Text(title,
                        style: Theme.of(context).textTheme.titleSmall,
                        maxLines: 1, overflow: TextOverflow.ellipsis),
                  ),
                ),
                if (state.running)
                  const SizedBox(
                    width: 16, height: 16,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  ),
              ],
            ),
            const SizedBox(height: 8),
            LinearProgressIndicator(
              value: state.total <= 0 ? 1 : state.progress.clamp(0, 1),
            ),
            const SizedBox(height: 6),
            Text(
              '${state.done} / ${state.total}'
              '${state.failed > 0 ? S.failedTag(state.failed) : ''}'
              '${state.paused ? S.pausedTag : ''}',
              style: const TextStyle(fontSize: 12),
            ),
            if (state.cfBlocked)
              Padding(
                padding: const EdgeInsets.only(top: 4),
                child: Text(
                  S.cfBlockedHint,
                  style:
                      TextStyle(fontSize: 12, color: Theme.of(context).colorScheme.error),
                ),
              ),
            if (state.error != null)
              Padding(
                padding: const EdgeInsets.only(top: 4),
                child: Text(state.error!,
                    maxLines: 3,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                        fontSize: 11, color: Theme.of(context).colorScheme.error)),
              ),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              children: [
                if (state.running)
                  FilledButton.tonal(
                    onPressed: () => downloads.pause(bookId),
                    child: const Text(S.pause),
                  ),
                if (state.cfBlocked)
                  FilledButton(
                    onPressed: () => _solveCf(context, downloads),
                    child: const Text(S.reverifyCf),
                  ),
                if ((state.paused && !state.cfBlocked) || state.failed > 0)
                  FilledButton.tonal(
                    onPressed: () => downloads.resume(bookId),
                    child: Text(state.failed > 0 ? S.retryDownload : S.resume),
                  ),
                OutlinedButton(
                  onPressed: () => downloads.cancel(bookId),
                  child: const Text(S.cancel),
                ),
                TextButton(
                  onPressed: () => downloads.clearState(bookId),
                  child: const Text(S.clearRecord),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _solveCf(BuildContext context, DownloadManager downloads) async {
    final library = context.read<LibraryService>();
    final book = library.books.where((b) => b.id == bookId).firstOrNull;
    final http = context.read<HttpService>();
    final ok = await CfSolver.solve(
      context,
      http,
      url: book?.sourceId != null
          ? context.read<SourceRegistry>().byId(book!.sourceId).baseUrl
          : 'https://twkan.com/',
    );
    if (ok) downloads.resume(bookId);
  }
}
