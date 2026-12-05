import 'package:flutter_test/flutter_test.dart';
import 'package:novel_reader/services/custom_source_store.dart';
import 'package:novel_reader/services/db.dart';
import 'package:novel_reader/services/settings.dart';
import 'package:novel_reader/services/source_def_store.dart';
import 'package:novel_reader/services/sync_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

SyncService makeService() => SyncService(
      db: AppDatabase(),
      settings: SettingsService(),
      customStore: CustomSourceStore(),
      defStore: SourceDefStore(),
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('載入完成前按儲存不會把已存的帳密蓋成空白', () async {
    SharedPreferences.setMockInitialValues({
      'sync_enabled': true,
      'sync_webdav_url': 'https://cloud.example.com/dav/',
      'sync_webdav_user': 'mark',
      'sync_file_name': 'novel-sync.nsync',
    });
    final s = makeService();
    // 模擬「同步頁先建立、設定還沒載完」時的空值
    s.enabled = false;
    s.webdavUrl = '';
    s.webdavUser = '';
    await s.saveConfig();

    final sp = await SharedPreferences.getInstance();
    expect(sp.getBool('sync_enabled'), isTrue);
    expect(sp.getString('sync_webdav_url'), 'https://cloud.example.com/dav/');
    expect(sp.getString('sync_webdav_user'), 'mark');
  });

  test('load() 讀回已存設定並標記 loaded（只載入一次）', () async {
    SharedPreferences.setMockInitialValues({
      'sync_webdav_url': 'https://cloud.example.com/dav/',
      'sync_webdav_user': 'mark',
      'sync_enabled': true,
    });
    final s = makeService();
    expect(s.loaded, isFalse);
    await s.load();
    expect(s.loaded, isTrue);
    expect(s.webdavUser, 'mark');
    expect(s.webdavUrl, 'https://cloud.example.com/dav/');

    // 第二次 load 不應覆蓋記憶體裡的變更
    s.webdavUser = 'edited';
    await s.load();
    expect(s.webdavUser, 'edited');
  });
}
