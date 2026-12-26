import 'package:flutter/material.dart';

import '../models/models.dart';

/// 閱讀器內的目錄抽屜：章節清單、目前章節高亮、點一下直接跳章。
/// 開啟時會自動捲到目前章節附近。
class ChapterDrawer extends StatefulWidget {
  final List<ChapterRef> chapters;
  final int currentIndex;
  final void Function(int index) onPick;

  const ChapterDrawer({
    super.key,
    required this.chapters,
    required this.currentIndex,
    required this.onPick,
  });

  @override
  State<ChapterDrawer> createState() => _ChapterDrawerState();
}

class _ChapterDrawerState extends State<ChapterDrawer> {
  static const double _itemExtent = 54;
  late final ScrollController _ctl;

  @override
  void initState() {
    super.initState();
    // 讓目前章節大約出現在上方第 3 列
    final start = (widget.currentIndex - 2).clamp(0, widget.chapters.length);
    _ctl = ScrollController(initialScrollOffset: start * _itemExtent);
  }

  @override
  void dispose() {
    _ctl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final total = widget.chapters.length;
    return Drawer(
      width: MediaQuery.of(context).size.width * 0.82,
      child: SafeArea(
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 8, 8),
              child: Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text('目錄',
                            style: theme.textTheme.titleMedium
                                ?.copyWith(fontWeight: FontWeight.bold)),
                        const SizedBox(height: 2),
                        Text('共 $total 章・目前第 ${widget.currentIndex + 1} 章',
                            style: theme.textTheme.bodySmall),
                      ],
                    ),
                  ),
                  IconButton(
                    tooltip: '關閉目錄',
                    icon: const Icon(Icons.close),
                    onPressed: () => Navigator.of(context).pop(),
                  ),
                ],
              ),
            ),
            const Divider(height: 1),
            Expanded(
              child: total == 0
                  ? const Center(child: Text('沒有章節'))
                  : ListView.builder(
                      controller: _ctl,
                      itemExtent: _itemExtent,
                      itemCount: total,
                      itemBuilder: (context, i) {
                        final cur = i == widget.currentIndex;
                        final ch = widget.chapters[i];
                        return InkWell(
                          onTap: () {
                            Navigator.of(context).pop();
                            widget.onPick(i);
                          },
                          child: Container(
                            color: cur
                                ? theme.colorScheme.primary
                                    .withValues(alpha: 0.10)
                                : null,
                            padding: const EdgeInsets.symmetric(horizontal: 16),
                            child: Row(
                              children: [
                                SizedBox(
                                  width: 44,
                                  child: Text(
                                    '${i + 1}',
                                    style: TextStyle(
                                      fontSize: 12,
                                      color: cur
                                          ? theme.colorScheme.primary
                                          : theme.hintColor,
                                      fontWeight:
                                          cur ? FontWeight.bold : FontWeight.normal,
                                    ),
                                  ),
                                ),
                                Expanded(
                                  child: Text(
                                    ch.title,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      fontSize: 14,
                                      fontWeight:
                                          cur ? FontWeight.bold : FontWeight.normal,
                                      color: cur ? theme.colorScheme.primary : null,
                                    ),
                                  ),
                                ),
                                if (cur)
                                  Padding(
                                    padding: const EdgeInsets.only(left: 6),
                                    child: Text(
                                      '目前',
                                      style: TextStyle(
                                          fontSize: 11,
                                          color: theme.colorScheme.primary),
                                    ),
                                  ),
                              ],
                            ),
                          ),
                        );
                      },
                    ),
            ),
          ],
        ),
      ),
    );
  }
}
