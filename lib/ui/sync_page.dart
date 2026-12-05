import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../services/library_service.dart';
import '../services/sync_service.dart';

/// 雲端同步（設定 → 進階）
///
/// 把「書庫＋閱讀進度＋書籤＋書源」打包成**加密檔案**，放到你自己的雲端：
/// - WebDAV（Nextcloud／Synology…）：可自動同步
/// - 沒有 WebDAV：用「匯出／匯入檔案」手動同步（存到 iCloud Drive／Google Drive 都可以）
///
/// 不會同步：Cloudflare cookie、已下載內文。
class SyncPage extends StatefulWidget {
  const SyncPage({super.key});

  @override
  State<SyncPage> createState() => _SyncPageState();
}

class _SyncPageState extends State<SyncPage> {
  late final TextEditingController _url;
  late final TextEditingController _user;
  late final TextEditingController _pass;
  late final TextEditingController _syncPass;
  late final TextEditingController _file;

  bool _busy = false;
  String _msg = '';

  @override
  void initState() {
    super.initState();
    final s = context.read<SyncService>();
    _url = TextEditingController(text: s.webdavUrl);
    _user = TextEditingController(text: s.webdavUser);
    _pass = TextEditingController(text: s.webdavPassword);
    _syncPass = TextEditingController(text: s.syncPassword);
    _file = TextEditingController(text: s.fileName);
    // 保險：設定若還沒載入完（少數情況下列表已經建立），載完再把值補進欄位。
    if (!s.loaded) {
      s.load().then((_) {
        if (mounted) _fillFromService();
      });
    }
  }

  /// 把服務裡已載入的設定填回輸入框（只在載入完成後呼叫）。
  void _fillFromService() {
    final s = context.read<SyncService>();
    if (!s.loaded) return;
    _url.text = s.webdavUrl;
    _user.text = s.webdavUser;
    _pass.text = s.webdavPassword;
    _syncPass.text = s.syncPassword;
    _file.text = s.fileName;
  }

  @override
  void dispose() {
    _url.dispose();
    _user.dispose();
    _pass.dispose();
    _syncPass.dispose();
    _file.dispose();
    super.dispose();
  }

  SyncService get _sync => context.read<SyncService>();

  Future<void> _save() async {
    final s = _sync;
    s.webdavUrl = _url.text.trim();
    s.webdavUser = _user.text.trim();
    s.webdavPassword = _pass.text;
    s.syncPassword = _syncPass.text;
    s.fileName = _file.text.trim().isEmpty ? 'novel-sync.nsync' : _file.text.trim();
    await s.saveConfig();
    if (!mounted) return;
    setState(() => _msg = '設定已儲存');
  }

  Future<void> _run(Future<String> Function() action, {bool refreshShelf = false}) async {
    setState(() {
      _busy = true;
      _msg = '';
    });
    try {
      await _save();
      final r = await action();
      if (refreshShelf && mounted) {
        await context.read<LibraryService>().load();
      }
      if (mounted) setState(() => _msg = r);
    } catch (e) {
      if (mounted) setState(() => _msg = '$e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  String _fmt(int ms) {
    if (ms <= 0) return '（還沒同步過）';
    final d = DateTime.fromMillisecondsSinceEpoch(ms);
    String two(int v) => v.toString().padLeft(2, '0');
    return '${d.year}/${two(d.month)}/${two(d.day)} ${two(d.hour)}:${two(d.minute)}';
  }

  Future<void> _exportFile() async {
    setState(() {
      _busy = true;
      _msg = '';
    });
    try {
      await _save();
      final bytes = await _sync.exportBytes();
      final uri = await FilePicker.saveFile(
        dialogTitle: '儲存同步檔',
        fileName: 'novel-sync.nsync',
        bytes: bytes,
      );
      if (mounted) {
        setState(() => _msg = uri == null
            ? '已取消'
            : '已匯出同步檔（${(bytes.length / 1024).round()} KB）\n'
                '可存到 iCloud Drive／Google Drive 再傳給另一台');
      }
    } catch (e) {
      if (mounted) setState(() => _msg = '$e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _importFile() async {
    setState(() {
      _busy = true;
      _msg = '';
    });
    try {
      await _save();
      final picked = await FilePicker.pickFile(dialogTitle: '選擇同步檔');
      if (picked == null) {
        if (mounted) setState(() => _msg = '已取消');
        return;
      }
      final bytes = await picked.readAsBytes();
      final r = await _sync.importBytes(bytes);
      if (mounted) await context.read<LibraryService>().load();
      if (mounted) setState(() => _msg = r);
    } catch (e) {
      if (mounted) setState(() => _msg = '$e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final s = context.watch<SyncService>();
    if (!s.loaded) {
      // 設定還沒從磁碟讀完就先不要顯示輸入框：
      // 空白欄位一旦被存回去，磁碟上的帳密就真的沒了。
      return Scaffold(
        appBar: AppBar(title: const Text('雲端同步')),
        body: const Center(child: CircularProgressIndicator()),
      );
    }
    return Scaffold(
      appBar: AppBar(title: const Text('雲端同步')),
      body: ListView(
        padding: const EdgeInsets.all(12),
        children: [
          Text(
            '把「書庫、閱讀進度、書籤、書源」打包成**加密檔案**，放到你自己的雲端，'
            '多台裝置就能同步。\n'
            '檔案用「同步密碼」加密（AES-256-GCM），雲端服務商看不到內容。\n'
            '不會同步：Cloudflare 通行 cookie、已下載的小說內文。',
            style: Theme.of(context).textTheme.bodySmall,
          ),
          const SizedBox(height: 8),
          if ((s.enabled || s.webdavUrl.trim().isNotEmpty) &&
              s.syncPassword.trim().isEmpty) ...[
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: Theme.of(context).colorScheme.errorContainer,
                borderRadius: BorderRadius.circular(8),
              ),
              child: Text(
                '同步密碼讀不到（系統更新後加密儲存可能被清掉）。\n'
                '雲端上的同步檔還在，重新輸入原本的同步密碼即可；'
                'WebDAV 帳號密碼也請一併確認。',
                style: Theme.of(context).textTheme.bodySmall,
              ),
            ),
            const SizedBox(height: 8),
          ],
          if (!s.secretsStored) ...[
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: Theme.of(context).colorScheme.errorContainer,
                borderRadius: BorderRadius.circular(8),
              ),
              child: Text(
                '密碼沒有存進系統的加密儲存，重開 App 後會消失。\n'
                '請先抄下這組密碼；若每次重開都要重輸，就是系統 Keychain／'
                'Keystore 不讓這個簽章寫入。',
                style: Theme.of(context).textTheme.bodySmall,
              ),
            ),
            const SizedBox(height: 8),
          ],
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            value: s.enabled,
            onChanged: (v) async {
              s.enabled = v;
              await s.saveConfig();
            },
            title: const Text('啟用自動同步'),
            subtitle: const Text('開啟 App／回到前景時自動同步（Android／iOS 皆同；'
                'iOS 背景時由系統決定時機）'),
          ),
          const Divider(),
          Text('同步密碼', style: Theme.of(context).textTheme.titleSmall),
          const SizedBox(height: 4),
          Text(
            '所有裝置要用同一個密碼。忘記密碼就無法解密雲端上的檔案（資料還在，但讀不出來）。',
            style: Theme.of(context).textTheme.bodySmall,
          ),
          const SizedBox(height: 6),
          TextField(
            controller: _syncPass,
            obscureText: true,
            decoration: const InputDecoration(
              labelText: '同步密碼（必填）',
              border: OutlineInputBorder(),
              isDense: true,
            ),
          ),
          const SizedBox(height: 14),
          Text('WebDAV（可自動同步）', style: Theme.of(context).textTheme.titleSmall),
          const SizedBox(height: 6),
          TextField(
            controller: _url,
            decoration: const InputDecoration(
              labelText: 'WebDAV 資料夾網址（要以 / 結尾）',
              hintText: 'https://cloud.example.com/remote.php/dav/files/我/novel/',
              border: OutlineInputBorder(),
              isDense: true,
            ),
          ),
          const SizedBox(height: 8),
          Row(children: [
            Expanded(
              child: TextField(
                controller: _user,
                decoration: const InputDecoration(
                  labelText: '帳號',
                  border: OutlineInputBorder(),
                  isDense: true,
                ),
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: TextField(
                controller: _pass,
                obscureText: true,
                decoration: const InputDecoration(
                  labelText: '密碼',
                  border: OutlineInputBorder(),
                  isDense: true,
                ),
              ),
            ),
          ]),
          const SizedBox(height: 8),
          TextField(
            controller: _file,
            decoration: const InputDecoration(
              labelText: '檔名',
              border: OutlineInputBorder(),
              isDense: true,
            ),
          ),
          const SizedBox(height: 8),
          Row(children: [
            Expanded(
              child: OutlinedButton.icon(
                onPressed: _busy
                    ? null
                    : () => _run(() async {
                          final b = _sync.buildBackend();
                          if (b == null) throw Exception('請先填 WebDAV 網址');
                          return b.testConnection();
                        }),
                icon: const Icon(Icons.wifi_tethering, size: 18),
                label: const Text('測試連線'),
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: FilledButton.icon(
                onPressed: (_busy || !s.ready)
                    ? null
                    : () => _run(() => _sync.syncNow(), refreshShelf: true),
                icon: const Icon(Icons.sync, size: 18),
                label: const Text('立即同步'),
              ),
            ),
          ]),
          const SizedBox(height: 14),
          Text('同步內容', style: Theme.of(context).textTheme.titleSmall),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            dense: true,
            value: s.syncChapters,
            onChanged: (v) async {
              s.syncChapters = v;
              await s.saveConfig();
            },
            title: const Text('同步章節清單'),
            subtitle: const Text('另一台裝置不必重新抓目錄（資料量較大）'),
          ),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            dense: true,
            value: s.syncSettings,
            onChanged: (v) async {
              s.syncSettings = v;
              await s.saveConfig();
            },
            title: const Text('同步閱讀器設定'),
            subtitle: const Text('字級、主題、TTS 等（手機大小不同時可能不想同步）'),
          ),
          const SizedBox(height: 8),
          Text('上次同步：${_fmt(s.lastSyncAt)}',
              style: Theme.of(context).textTheme.bodySmall),
          if (s.lastResult.isNotEmpty)
            Text(s.lastResult, style: Theme.of(context).textTheme.bodySmall),
          // F7：合併差異／衝突說明（採用哪台的進度、雲端刪了哪些書…）
          if (s.lastMergeNotes.isNotEmpty) ...[
            const SizedBox(height: 8),
            Text('這次同步做了什麼：', style: Theme.of(context).textTheme.bodySmall),
            for (final n in s.lastMergeNotes)
              Padding(
                padding: const EdgeInsets.only(top: 2),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text('・', style: TextStyle(fontSize: 12)),
                    Expanded(
                      child: Text(n,
                          style: Theme.of(context).textTheme.bodySmall),
                    ),
                  ],
                ),
              ),
          ],
          if (_msg.isNotEmpty) ...[
            const SizedBox(height: 10),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: Theme.of(context).colorScheme.secondaryContainer,
                borderRadius: BorderRadius.circular(8),
              ),
              child: Text(_msg),
            ),
          ],
          if (_busy) ...[
            const SizedBox(height: 12),
            const Center(child: CircularProgressIndicator()),
          ],
          const Divider(height: 32),
          Text('沒有 WebDAV？用檔案手動同步',
              style: Theme.of(context).textTheme.titleSmall),
          const SizedBox(height: 4),
          Text(
            '匯出後把檔案存到 iCloud Drive／Google Drive，另一台再匯入即可。'
            '（兩台都要用同一個同步密碼）',
            style: Theme.of(context).textTheme.bodySmall,
          ),
          const SizedBox(height: 8),
          Row(children: [
            Expanded(
              child: OutlinedButton.icon(
                onPressed: (_busy || s.syncPassword.isEmpty) ? null : _exportFile,
                icon: const Icon(Icons.file_upload_outlined, size: 18),
                label: const Text('匯出同步檔'),
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: OutlinedButton.icon(
                onPressed: (_busy || s.syncPassword.isEmpty) ? null : _importFile,
                icon: const Icon(Icons.file_download_outlined, size: 18),
                label: const Text('匯入同步檔'),
              ),
            ),
          ]),
          const SizedBox(height: 24),
        ],
      ),
    );
  }
}
