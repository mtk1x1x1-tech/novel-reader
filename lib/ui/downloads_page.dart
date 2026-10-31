import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../models/models.dart';
import '../services/cf_solver.dart';
import '../services/download_manager.dart';
import '../services/http_service.dart';
import '../services/library_service.dart';
import 'book_detail_page.dart';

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
            Text('沒有下載任務', style: Theme.of(context).textTheme.titleMedium),
            const SizedBox(height: 8),
            Text('在書籍詳情頁點「批次下載」即可離線閱讀',
                style: Theme.of(context).textTheme.bodySmall),
          ],
        ),
      );
    }

    return ListView(
      padding: const EdgeInsets.all(12),
      children: [
        for (final entry in states.entries)
          _DownloadCard(bookId: entry.key, state: entry.value),
      ],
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
    final title = book?.title ?? '書籍 #$bookId';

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
              '${state.failed > 0 ? '，失敗 ${state.failed}' : ''}'
              '${state.paused ? '（已暫停）' : ''}',
              style: const TextStyle(fontSize: 12),
            ),
            if (state.cfBlocked)
              Padding(
                padding: const EdgeInsets.only(top: 4),
                child: Text(
                  '這個書源需要 Cloudflare 驗證，驗證後可繼續下載',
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
                    child: const Text('暫停'),
                  ),
                if (state.cfBlocked)
                  FilledButton(
                    onPressed: () => _solveCf(context, downloads),
                    child: const Text('重新驗證'),
                  ),
                if ((state.paused && !state.cfBlocked) || state.failed > 0)
                  FilledButton.tonal(
                    onPressed: () => downloads.resume(bookId),
                    child: Text(state.failed > 0 ? '重試' : '繼續'),
                  ),
                OutlinedButton(
                  onPressed: () => downloads.cancel(bookId),
                  child: const Text('取消'),
                ),
                TextButton(
                  onPressed: () => downloads.clearState(bookId),
                  child: const Text('清除紀錄'),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _solveCf(BuildContext context, DownloadManager downloads) async {
    final http = context.read<HttpService>();
    final ok = await CfSolver.solve(
      context,
      http,
      url: 'https://twkan.com/',
    );
    if (ok) downloads.resume(bookId);
  }
}
