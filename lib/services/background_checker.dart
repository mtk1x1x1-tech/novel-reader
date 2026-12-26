import 'dart:io' show Platform;

import 'package:flutter/foundation.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:workmanager/workmanager.dart';

import '../l10n/strings.dart';
import '../models/models.dart';
import 'bootstrap.dart';
import 'http_service.dart';
import 'library_service.dart';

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

    // 背景 isolate：無 WebView（不接 webGet/webPost/webBytes），
    // 遇 CF 丟 CfChallengeException → 通知使用者回 App 驗證
    final boot = await bootstrapServices(webFetcher: false);
    final db = boot.db;
    final registry = boot.registry;
    final books = await db.getBooks();
    // 一次性實例：只是收斂「合併新章節＋徽章累加」邏輯到 LibraryService
    // （背景 isolate 沒有監聽者，notifyListeners 無害）
    final library = LibraryService(db);

    var notified = 0;
    var cfBlocked = false;
    final failed = <String>[];
    for (final b in books) {
      final id = b.id;
      if (id == null) continue;
      try {
        final source = registry.byId(b.sourceId);
        final tail =
            await source.loadToc(b.bookKey, knownChapterCount: b.totalChapters);
        final added = await library.mergeNewChapters(b, tail);
        if (added > 0 && notified < 6) {
          await _showNotification(b, added);
          notified++;
        }
      } on CfChallengeException {
        cfBlocked = true; // 背景無法開 WebView，通知使用者回 App 驗證
      } catch (_) {
        // 單書失敗不中斷
        failed.add(b.title);
      }
    }
    if (cfBlocked) {
      await _showSimpleNotification(
        id: 999,
        title: S.notifCfTitle,
        body: S.notifCfBody,
      );
    }
    if (failed.isNotEmpty) {
      await _showSimpleNotification(
        id: 998,
        title: '更新檢查失敗',
        body: '${failed.length} 本無法更新：${failed.join('、')}（網路或站點問題），打開 App 重試',
      );
    }
  }

  static Future<void> _showNotification(Book b, int added) async {
    await _showSimpleNotification(
      id: b.id!,
      title: S.notifUpdateTitle(b.title),
      body: S.notifUpdateBody(added),
    );
  }

  static Future<void> _showSimpleNotification(
      {required int id, required String title, required String body}) async {
    try {
      const details = NotificationDetails(
        android: AndroidNotificationDetails(
          channelId,
          S.notifChannelName,
          channelDescription: S.notifChannelDesc,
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
