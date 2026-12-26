import 'dart:io';

import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:url_launcher/url_launcher.dart';

import 'package:flutter_inappwebview/flutter_inappwebview.dart';

import '../app_info.dart';
import '../l10n/strings.dart';
import 'guards.dart';
import '../services/background_checker.dart';
import '../services/db.dart';
import '../services/http_service.dart';
import '../services/settings.dart';
import 'source_manager_page.dart';
import 'sync_page.dart';
import 'widgets.dart';

/// 設定頁：背景更新通知、自動下載、閱讀體驗
class SettingsPage extends StatefulWidget {
  const SettingsPage({super.key});

  @override
  State<SettingsPage> createState() => _SettingsPageState();
}

class _SettingsPageState extends State<SettingsPage> {
  bool _permissionGranted = true;

  @override
  void initState() {
    super.initState();
    _checkPermission();
  }

  Future<void> _checkPermission() async {
    final granted = await BackgroundChecker.requestPermission();
    if (mounted) setState(() => _permissionGranted = granted);
  }

  /// 清除所有網站的通行 cookie（加密儲存 + WebView 兩邊）
  Future<void> _clearCredentials(BuildContext context) async {
    final ok = await confirmDialog(
      context,
      title: '清除網站通行資格？',
      message: '會刪除已保存的 Cloudflare 通行 cookie 與瀏覽器 cookie。\n'
          '書架與已下載的內容不受影響，但下次進入該網站要重新驗證。',
      confirmLabel: '清除',
    );
    if (!ok || !context.mounted) return;
    final http = context.read<HttpService>();
    final messenger = ScaffoldMessenger.of(context);
    await http.clearAllCredentials();
    try {
      await CookieManager.instance().deleteAllCookies();
    } catch (_) {}
    if (context.mounted) {
      messenger.showSnackBar(
        const SnackBar(content: Text('已清除通行資格與瀏覽器 cookie')),
      );
    }
  }

  /// 檢查新版本：打 GitHub Releases API，比對目前版本，有新版就開下載頁
  /// （純手動觸發，不做遙測；API 回非 JSON 時退回 HTML 解析）
  Future<void> _checkNewVersion(BuildContext context) async {
    final http = context.read<HttpService>();
    final messenger = ScaffoldMessenger.of(context);
    try {
      final body = await http.get(
        'https://api.github.com/repos/mtk1x1x1-tech/novel-reader/releases/latest',
        userAgent: 'novel-reader',
        detectCf: false,
      );
      String? latest;
      String? url;
      try {
        final json = jsonDecode(body);
        latest = (json['tag_name'] as String?)?.replaceFirst('v', '');
        url = json['html_url'] as String?;
      } catch (_) {
        // 非 JSON（Accept 讓 GitHub 回了 HTML）→ 從頁面找第一個 vX.Y.Z
        final m = RegExp(r'v(\d+\.\d+\.\d+)').firstMatch(body);
        latest = m?.group(1);
      }
      if (!context.mounted) return;
      if (latest == null || latest.isEmpty) {
        messenger.showSnackBar(const SnackBar(content: Text('檢查失敗：找不到最新版本')));
        return;
      }
      if (_compareVersion(latest, appVersion) <= 0) {
        messenger.showSnackBar(
            SnackBar(content: Text('已是最新版本 $latest')));
        return;
      }
      await showDialog<bool>(
        context: context,
        builder: (c) => AlertDialog(
          title: const Text('有新版本'),
          content: Text('目前 $appVersion → 最新 $latest\n'
              '要去下載頁下載安裝嗎？'),
          actions: [
            TextButton(onPressed: () => Navigator.pop(c, false),
                child: const Text('知道了')),
            FilledButton(
              onPressed: () async {
                Navigator.pop(c, true);
                final target = url ?? 'https://github.com/mtk1x1x1-tech/novel-reader/releases';
                if (await launchUrl(Uri.parse(target),
                    mode: LaunchMode.externalApplication)) {
                  return;
                }
                if (context.mounted) {
                  ScaffoldMessenger.of(context).showSnackBar(
                      const SnackBar(content: Text('無法開啟下載頁，請用瀏覽器打開 GitHub')));
                }
              },
              child: const Text('去下載'),
            ),
          ],
        ),
      );
    } catch (e) {
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text('檢查失敗：${errMsg(e)}')));
      }
    }
  }

  /// 比對兩個版本（1.10.0 與 1.11.0）：>0 = a 較新、0 = 相同、<0 = a 較舊
  static int _compareVersion(String a, String b) {
    final pa = a.split('.').map((s) => int.tryParse(s) ?? 0).toList();
    final pb = b.split('.').map((s) => int.tryParse(s) ?? 0).toList();
    for (var i = 0; i < 3; i++) {
      final x = i < pa.length ? pa[i] : 0;
      final y = i < pb.length ? pb[i] : 0;
      if (x != y) return x.compareTo(y);
    }
    return 0;
  }

  /// 修復網頁元件（iOS/Android 通用）：一鍵重置內建瀏覽器能清的一切
  Future<void> _repairWebComponents(BuildContext context) async {
    final ok = await confirmDialog(
      context,
      title: '修復網頁元件？',
      message: '會重置內建瀏覽器的通行憑證、cookies 與所有網站資料（書架／書籍不受影響）。\n\n'
          '用於：Cloudflare 驗證一直轉圈、過不了、或網頁整個打不開。\n\n'
          '重置後請完全關閉 App 再開一次。',
      confirmLabel: '重置',
    );
    if (!ok || !context.mounted) return;
    final http = context.read<HttpService>();
    // 1) App 自己的通行憑證（雲端同步資料不受影響）
    await http.clearAllCredentials();
    // 2) WebView 的 cookies
    try {
      await CookieManager.instance().deleteAllCookies();
    } catch (_) {}
    // 3) WebView 的所有網站資料（含 HTTP 磁碟快取／localStorage／IndexedDB…）
    //    這才是能救「內建瀏覽器整個打不開」的關鍵（iOS 上相當於重置 WebKit 容器）
    try {
      await WebStorageManager.instance().removeDataModifiedSince(
          dataTypes: WebsiteDataType.ALL, date: DateTime(1970));
    } catch (_) {}
    // 4) 封面磁碟快取
    try {
      await CoverDiskCache.clear();
    } catch (_) {}
    if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
          content: Text('已重置網頁元件。請完全關閉 App 再開一次。'),
          duration: Duration(seconds: 5)));
    }
  }

  /// 離線容量管理：顯示已下載內容總佔用，確認後清除全部已下載內容
  /// （保留目錄、閱讀進度與書籤，下次打開章節時重新抓）
  Future<void> _manageOffline(BuildContext context) async {
    final db = context.read<AppDatabase>();
    final usage = await db.offlineUsage();
    if (!context.mounted) return;
    if (usage.bytes == 0) {
      ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('目前沒有已下載內容')));
      return;
    }
    final ok = await confirmDialog(
      context,
      title: '清除已下載內容？',
      message: '已下載的章節內容佔 ${usage.human}（${usage.chapters} 章、${usage.books} 本）。\n'
          '清除後只保留目錄、閱讀進度與書籤，下次打開章節時會重新下載。\n'
          '確定要清除嗎？',
      confirmLabel: '清除',
    );
    if (ok == true) {
      final n = await db.clearAllDownloadedChapters();
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text('已清除 $n 章下載內容（進度與書籤保留）')));
      }
    }
  }

  Future<void> _onBgToggle(bool v, SettingsService settings) async {
    if (v) {
      // 開啟時先要通知權限
      final granted = await BackgroundChecker.requestPermission();
      if (mounted) setState(() => _permissionGranted = granted);
      if (!granted) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(content: Text('未取得通知權限，請到系統設定開啟本 App 的通知')),
          );
        }
      }
    }
    await settings.setBgUpdateCheck(v);
    await BackgroundChecker.syncSchedule(SettingsSnapshot(
      bgUpdateCheck: v,
      bgCheckHours: settings.bgCheckHours,
    ));
  }

  Future<void> _onHoursChange(int v, SettingsService settings) async {
    await settings.setBgCheckHours(v);
    await BackgroundChecker.syncSchedule(SettingsSnapshot(
      bgUpdateCheck: settings.bgUpdateCheck,
      bgCheckHours: v,
    ));
  }

  @override
  Widget build(BuildContext context) {
    final settings = context.watch<SettingsService>();
    return Scaffold(
      appBar: AppBar(title: const Text('設定')),
      body: ListView(
        children: [
          if (!Platform.isIOS) ...[
            const _SectionHeader('更新通知'),
            SwitchListTile(
              secondary: const Icon(Icons.notifications_active_outlined),
              title: const Text('背景檢查更新'),
              subtitle: const Text('App 關閉時定期檢查書架書籍的新章節並通知（僅 Android）'),
              value: settings.bgUpdateCheck,
              onChanged: (v) => _onBgToggle(v, settings),
            ),
            if (settings.bgUpdateCheck)
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                child: Row(
                  children: [
                    const Text('檢查頻率：'),
                    const Spacer(),
                    SegmentedButton<int>(
                      segments: const [
                        ButtonSegment(value: 1, label: Text('1小時')),
                        ButtonSegment(value: 6, label: Text('6小時')),
                        ButtonSegment(value: 24, label: Text('每天')),
                      ],
                      selected: {settings.bgCheckHours},
                      onSelectionChanged: (v) => _onHoursChange(v.first, settings),
                      showSelectedIcon: false,
                    ),
                  ],
                ),
              ),
            if (settings.bgUpdateCheck && !_permissionGranted)
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 4),
                child: Text(
                  '⚠ 目前沒有通知權限，通知不會顯示',
                  style: TextStyle(color: Theme.of(context).colorScheme.error),
                ),
              ),
          ],
          SwitchListTile(
            secondary: const Icon(Icons.download_for_offline_outlined),
            title: const Text('自動下載新章節'),
            subtitle: const Text('檢查到新章節時，有下載紀錄的書自動補抓'),
            value: settings.autoDownloadNew,
            onChanged: (v) => settings.setAutoDownloadNew(v),
          ),
          SwitchListTile(
            secondary: const Icon(Icons.wifi),
            title: const Text(S.wifiOnlyTitle),
            subtitle: const Text(S.wifiOnlySubtitle),
            value: settings.wifiOnlyDownload,
            onChanged: (v) => settings.setWifiOnlyDownload(v),
          ),
          SwitchListTile(
            secondary: const Icon(Icons.image_outlined),
            title: const Text(S.coverAutoFill),
            subtitle: const Text(S.coverAutoFillHint),
            value: settings.autoCoverFill,
            onChanged: (v) => settings.setAutoCoverFill(v),
          ),
          const Divider(),
          const _SectionHeader('閱讀體驗'),
          SwitchListTile(
            secondary: const Icon(Icons.brightness_high_outlined),
            title: const Text('閱讀時保持螢幕亮著'),
            value: settings.keepScreenOn,
            onChanged: (v) => settings.setKeepScreenOn(v),
          ),
          const Divider(),
          const _SectionHeader('關於'),
          const ListTile(
            leading: Icon(Icons.info_outline),
            title: Text('追小說'),
            subtitle: Text('內建書源：twkan.com / m.xsw.tw / tw.zhswx.com\n'
                '本 App 純離線自用，不做任何資料上傳'),
          ),
          const Divider(),
          const _SectionHeader('隱私與資料'),
          ListTile(
            leading: const Icon(Icons.cleaning_services_outlined),
            title: const Text('清除網站通行資格'),
            subtitle: const Text('刪除已保存的 Cloudflare 通行 cookie 與瀏覽器 cookie。\n'
                '下一次進入該網站需要重新通過驗證。'),
            onTap: () => _clearCredentials(context),
          ),
          ListTile(
            leading: const Icon(Icons.build_outlined),
            title: const Text('修復網頁元件'),
            subtitle: const Text('一鍵重置內建瀏覽器（憑證／cookies／所有網站資料／封面快取）。\n'
                '驗證一直轉圈、過不了、或網頁打不開時用；重置後請完全關閉 App 再開。'),
            isThreeLine: true,
            onTap: () => _repairWebComponents(context),
          ),
          ListTile(
            leading: const Icon(Icons.storage_outlined),
            title: const Text('離線容量管理'),
            subtitle: const Text('查看已下載章節佔用的空間；清除下載內容不影響\n'
                '目錄、閱讀進度與書籤（下次打開章節時重新下載）。'),
            isThreeLine: true,
            onTap: () => _manageOffline(context),
          ),
          const Divider(),
          const _SectionHeader('進階'),
          ListTile(
            leading: const Icon(Icons.tune),
            title: const Text('書源管理'),
            subtitle: const Text('內建書源可改名／刪除（從探索隱藏，可復原）；\n'
                '也可新增自訂書源（會先實測 3 章內文才允許儲存）。'),
            isThreeLine: true,
            onTap: () => Navigator.of(context).push(
              MaterialPageRoute(builder: (_) => const SourceManagerPage()),
            ),
          ),
          ListTile(
            leading: const Icon(Icons.cloud_sync_outlined),
            title: const Text('雲端同步'),
            subtitle: const Text('書庫／閱讀進度／書籤／書源「加密後」同步到自己的雲端\n'
                '（WebDAV 可自動同步；也可用檔案手動同步）'),
            isThreeLine: true,
            onTap: () => Navigator.of(context).push(
              MaterialPageRoute(builder: (_) => const SyncPage()),
            ),
          ),
          ListTile(
            leading: const Icon(Icons.tag),
            title: const Text('版本'),
            subtitle: Text('$appVersionText\n$appBuildNote'),
            isThreeLine: true,
          ),
          ListTile(
            leading: const Icon(Icons.cloud_download_outlined),
            title: const Text('檢查新版本'),
            subtitle: const Text('手動檢查 GitHub 是否有更新（不做遙測）'),
            onTap: () => _checkNewVersion(context),
          ),
        ],
      ),
    );
  }
}

class _SectionHeader extends StatelessWidget {
  final String text;
  const _SectionHeader(this.text);

  @override
  Widget build(BuildContext context) {
    return Padding(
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
}
