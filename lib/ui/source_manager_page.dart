import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../services/custom_source_store.dart';
import '../services/settings.dart';
import '../services/source_def_store.dart';
import '../sources/source_registry.dart';
import 'custom_source_page.dart';
import 'source_format_help_page.dart';
import 'source_import_page.dart';

/// 書源管理（設定 → 進階）
///
/// - 內建書源：可**改名**、**刪除**（從「探索」隱藏，可復原）
/// - 自訂書源：新增／編輯／刪除（走自訂書源頁）
///
/// 刪除書源**不會**影響已下載的內容：閱讀器優先讀資料庫裡已下載的章節，
/// 只有「抓新章」會失敗，所以書架上的書仍可繼續看已下載的部分。
class SourceManagerPage extends StatelessWidget {
  const SourceManagerPage({super.key});

  Future<void> _rename(
      BuildContext context, String id, String currentName) async {
    final ctrl = TextEditingController(text: currentName);
    final settings = context.read<SettingsService>();
    try {
      final name = await showDialog<String>(
        context: context,
        builder: (c) => AlertDialog(
          title: const Text('修改顯示名稱'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text('留空白 = 還原預設名稱'),
              const SizedBox(height: 8),
              TextField(
                controller: ctrl,
                autofocus: true,
                decoration: const InputDecoration(border: OutlineInputBorder()),
              ),
            ],
          ),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(c), child: const Text('取消')),
            FilledButton(
              onPressed: () => Navigator.pop(c, ctrl.text),
              child: const Text('儲存'),
            ),
          ],
        ),
      );
      if (name != null) await settings.setSourceName(id, name);
    } finally {
      ctrl.dispose();
    }
  }

  Future<void> _hide(BuildContext context, String id, String name) async {
    final settings = context.read<SettingsService>();
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: Text('刪除「$name」？'),
        content: const Text(
            '這個書源會從「探索」消失，之後也不會再抓新章節。\n\n'
            '已經加入書架、且已下載的章節不受影響，仍可繼續閱讀。\n'
            '（隨時可以在這裡「復原」）'),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(c, false), child: const Text('取消')),
          FilledButton(
              onPressed: () => Navigator.pop(c, true), child: const Text('刪除')),
        ],
      ),
    );
    if (ok == true) await settings.disableSource(id);
  }

  @override
  Widget build(BuildContext context) {
    final registry = context.read<SourceRegistry>();
    final store = context.watch<CustomSourceStore>();
    final defStore = context.watch<SourceDefStore>();
    final settings = context.watch<SettingsService>();
    final builtins = registry.builtinAll;

    return Scaffold(
      appBar: AppBar(title: const Text('書源管理')),
      body: ListView(
        children: [
          const _Header('內建書源'),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
            child: Text(
              '可以改名（只影響顯示）或刪除（從探索隱藏，可復原）。',
              style: Theme.of(context).textTheme.bodySmall,
            ),
          ),
          for (final s in builtins)
            Builder(builder: (context) {
              final hidden = settings.isSourceDisabled(s.id);
              final renamed = settings.sourceName(s.id) != null;
              return ListTile(
                leading: Icon(hidden ? Icons.visibility_off : Icons.public),
                title: Text(s.name),
                subtitle: Text([
                  s.id,
                  if (renamed) '（已改名）',
                  if (hidden) '已刪除：不會出現在探索',
                ].join('　')),
                trailing: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    IconButton(
                      tooltip: '改名',
                      icon: const Icon(Icons.drive_file_rename_outline, size: 20),
                      onPressed: () => _rename(context, s.id, s.name),
                    ),
                    if (hidden)
                      IconButton(
                        tooltip: '復原',
                        icon: const Icon(Icons.restore, size: 20),
                        onPressed: () => settings.enableSource(s.id),
                      )
                    else
                      IconButton(
                        tooltip: '刪除',
                        icon: const Icon(Icons.delete_outline, size: 20),
                        onPressed: () => _hide(context, s.id, s.name),
                      ),
                  ],
                ),
              );
            }),
          const Divider(),
          const _Header('自訂書源'),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
            child: Text(
              '新增時會實際抓取 3 個章節測試內文，測試通過才能儲存。',
              style: Theme.of(context).textTheme.bodySmall,
            ),
          ),
          ListTile(
            leading: const Icon(Icons.extension_outlined),
            title: Text('管理自訂書源（${store.rules.length}）'),
            subtitle: const Text('新增／編輯解析規則、刪除書源與已下載內容'),
            trailing: const Icon(Icons.chevron_right),
            onTap: () => Navigator.of(context).push(
              MaterialPageRoute(builder: (_) => const CustomSourceListPage()),
            ),
          ),
          if (defStore.defs.isNotEmpty) ...[
            const Divider(),
            const _Header('已匯入的書源'),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
              child: Text(
                '由書源設定檔匯入；同樣可以改名或刪除。',
                style: Theme.of(context).textTheme.bodySmall,
              ),
            ),
            for (final d in defStore.defs)
              Builder(builder: (context) {
                final sid = 'def:${d.id}';
                final hidden = settings.isSourceDisabled(sid);
                return ListTile(
                  leading: Icon(hidden ? Icons.visibility_off : Icons.inventory_2_outlined),
                  title: Text(settings.sourceName(sid) ?? d.name),
                  subtitle: Text([
                    d.id,
                    if (d.sampleBookUrl.isNotEmpty) '範例：${d.sampleBookUrl}',
                    if (hidden) '已刪除：不會出現在探索',
                  ].join('\n')),
                  isThreeLine: true,
                  trailing: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      IconButton(
                        tooltip: '改名',
                        icon: const Icon(Icons.drive_file_rename_outline, size: 20),
                        onPressed: () =>
                            _rename(context, sid, settings.sourceName(sid) ?? d.name),
                      ),
                      if (hidden)
                        IconButton(
                          tooltip: '復原',
                          icon: const Icon(Icons.restore, size: 20),
                          onPressed: () => settings.enableSource(sid),
                        )
                      else
                        IconButton(
                          tooltip: '刪除',
                          icon: const Icon(Icons.delete_outline, size: 20),
                          onPressed: () => _hide(context, sid, d.name),
                        ),
                      IconButton(
                        tooltip: '移除這個設定檔',
                        icon: const Icon(Icons.remove_circle_outline, size: 20),
                        onPressed: () async {
                          final ok = await showDialog<bool>(
                            context: context,
                            builder: (c) => AlertDialog(
                              title: Text('移除「${d.name}」設定檔？'),
                              content: const Text('只會移除這份書源定義；'
                                  '書架上已下載的內容不受影響。'),
                              actions: [
                                TextButton(
                                    onPressed: () => Navigator.pop(c, false),
                                    child: const Text('取消')),
                                FilledButton(
                                    onPressed: () => Navigator.pop(c, true),
                                    child: const Text('移除')),
                              ],
                            ),
                          );
                          if (ok == true) await defStore.remove(d.id);
                        },
                      ),
                    ],
                  ),
                );
              }),
          ],
          const Divider(),
          const _Header('書源設定檔'),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
            child: Text(
              '匯入別人（或 AI）寫好的書源設定檔，就能直接使用；\n'
              '也可以把現有書源匯出成設定檔備份、或請人修正。',
              style: Theme.of(context).textTheme.bodySmall,
            ),
          ),
          ListTile(
            leading: const Icon(Icons.file_upload_outlined),
            title: const Text('匯入／匯出設定檔'),
            subtitle: const Text('格式 novel-source/1；匯入時會實際測試 3 章內文'),
            trailing: const Icon(Icons.chevron_right),
            onTap: () => Navigator.of(context).push(
              MaterialPageRoute(builder: (_) => const SourceImportPage()),
            ),
          ),
          ListTile(
            leading: const Icon(Icons.help_outline),
            title: const Text('格式說明（可複製給 AI）'),
            subtitle: const Text('一鍵複製完整規格與範例，貼給 AI 請它產生設定檔'),
            trailing: const Icon(Icons.chevron_right),
            onTap: () => Navigator.of(context).push(
              MaterialPageRoute(builder: (_) => const SourceFormatHelpPage()),
            ),
          ),
          if (defStore.defs.isNotEmpty)
            ListTile(
              dense: true,
              leading: const Icon(Icons.inventory_2_outlined),
              title: Text('已匯入 ${defStore.defs.length} 個書源'),
              subtitle: Text(defStore.defs.map((d) => d.name).join('、'),
                  maxLines: 2, overflow: TextOverflow.ellipsis),
            ),
          const SizedBox(height: 24),
        ],
      ),
    );
  }
}

class _Header extends StatelessWidget {
  final String text;
  const _Header(this.text);

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.fromLTRB(16, 16, 16, 4),
        child: Text(
          text,
          style: TextStyle(
            color: Theme.of(context).colorScheme.primary,
            fontWeight: FontWeight.bold,
            fontSize: 13,
          ),
        ),
      );
}
