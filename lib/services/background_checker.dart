import 'dart:io' show Platform;

import 'package:flutter/foundation.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:workmanager/workmanager.dart';

import '../models/models.dart';
import 'custom_source_store.dart';
import 'db.dart';
import 'http_service.dart';
import 'settings.dart';
import 'source_def_store.dart';
import '../sources/source_registry.dart';

/// 背景更新檢查：workmanager 定時執行，
/// 有新章節 → 累加 pending_new + 發本地通知。
class BackgroundChecker {
  static const String taskName = 'novelReaderCheckUpdates';
  static const String channelId = 'novel_updates';

  static final FlutterLocalNotificationsPlugin _notif =
      FlutterLocalNotificationsPlugin();

  /// 初始化通知（前景/背景 isolate 都要呼叫）
  static Future<void> initNotifications() async {
    const settings = InitializationSettings(
      android: AndroidInitializationSettings('@mipmap/ic_launcher'),
      iOS: DarwinInitializationSettings(),
    );
    await _notif.initialize(settings: settings);
  }

  /// 要求通知權限（Android 13+ / iOS）
  static Future<bool> requestPermission() async {
    try {
      if (Platform.isAndroid) {
        final android = _notif.resolvePlatformSpecificImplementation<
            AndroidFlutterLocalNotificationsPlugin>();
        final granted = await android?.requestNotificationsPermission();
        return granted ?? false;
      }
      if (Platform.isIOS) {
        final ios =
            _notif.resolvePlatformSpecificImplementation<IOSFlutterLocalNotificationsPlugin>();
        final granted = await ios?.requestPermissions(alert: true, badge: true, sound: true);
        return granted ?? false;
      }
    } catch (_) {}
    return false;
  }

  /// 依設定註冊/取消週期任務（只在 Android 註冊；iOS 背景限制多，改由開 App 時的前景掃描替代）
  static Future<void> syncSchedule(SettingsSnapshot s) async {
    try {
      if (Platform.isAndroid && s.bgUpdateCheck) {
        await Workmanager().registerPeriodicTask(
          taskName,
          taskName,
          frequency: Duration(hours: s.bgCheckHours),
          constraints: Constraints(networkType: NetworkType.connected),
          existingWorkPolicy: ExistingPeriodicWorkPolicy.replace,
          backoffPolicy: BackoffPolicy.exponential,
        );
      } else {
        await Workmanager().cancelByUniqueName(taskName);
      }
    } catch (e) {
      debugPrint('workmanager 註冊失敗：$e');
    }
  }

  /// 背景執行的主流程（workmanager callback 呼叫）
  static Future<void> run() async {
    final sp = await SharedPreferences.getInstance();
    if (sp.getBool('bg_update_check') != true) return;

    final db = AppDatabase();
    final http = HttpService();
    await http.loadPersisted();
    final customStore = CustomSourceStore();
    await customStore.load();
    final settings = SettingsService();
    await settings.load();
    final defStore = SourceDefStore();
    await defStore.load();
    final registry = SourceRegistry(http, customStore, defStore, settings);
    final books = await db.getBooks();

    var notified = 0;
    var cfBlocked = false;
    for (final b in books) {
      final id = b.id;
      if (id == null) continue;
      try {
        final source = registry.byId(b.sourceId);
        final tail =
            await source.loadToc(b.bookKey, knownChapterCount: b.totalChapters);
        final added = await db.mergeToc(id, tail);
        if (added > 0) {
          final total = (await db.getChapters(id)).length;
          await db.updateBookFields(id, {
            'total_chapters': total,
            'updated_at': DateTime.now().millisecondsSinceEpoch,
          });
          await db.addPendingNew(id, added);
          if (notified < 6) {
            await _showNotification(b, added);
            notified++;
          }
        }
      } on CfChallengeException {
        cfBlocked = true; // 背景無法開 WebView，通知使用者回 App 驗證
      } catch (_) {
        // 單書失敗不中斷
      }
    }
    if (cfBlocked) {
      await _showSimpleNotification(
        id: 999,
        title: '需要 Cloudflare 驗證',
        body: '打開 App 並開啟該書籍即可完成驗證，之後背景檢查就能順利運作',
      );
    }
  }

  static Future<void> _showNotification(Book b, int added) async {
    await _showSimpleNotification(
      id: b.id!,
      title: '《${b.title}》有更新',
      body: '新增 $added 章（點開 App 查看並下載）',
    );
  }

  static Future<void> _showSimpleNotification(
      {required int id, required String title, required String body}) async {
    try {
      const details = NotificationDetails(
        android: AndroidNotificationDetails(
          channelId,
          '小說更新通知',
          channelDescription: '追蹤的書有新章節時通知',
          importance: Importance.max,
          priority: Priority.high,
        ),
        iOS: DarwinNotificationDetails(),
      );
      await _notif.show(id: id, title: title, body: body, notificationDetails: details);
    } catch (e) {
      debugPrint('通知失敗：$e');
    }
  }
}

/// 傳遞給 syncSchedule 的設定快照（避免背景類別依賴 UI 層的 service）
class SettingsSnapshot {
  final bool bgUpdateCheck;
  final int bgCheckHours;
  SettingsSnapshot({required this.bgUpdateCheck, required this.bgCheckHours});
}

/// workmanager 進入點（必須是 top-level function）
@pragma('vm:entry-point')
void callbackDispatcher() {
  Workmanager().executeTask((taskName, inputData) async {
    try {
      await BackgroundChecker.initNotifications();
      await BackgroundChecker.run();
    } catch (e) {
      debugPrint('背景檢查失敗：$e');
    }
    return true;
  });
}
