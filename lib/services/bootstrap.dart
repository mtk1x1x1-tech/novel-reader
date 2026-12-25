import '../sources/source_registry.dart';
import 'custom_source_store.dart';
import 'db.dart';
import 'http_service.dart';
import 'settings.dart';
import 'source_def_store.dart';
import 'web_fetcher.dart';

/// App 啟動時共用的「服務組裝」：
/// HttpService（＋可選 WebView 通道）→ Settings → 兩個 store → DB → Registry。
///
/// 原本 main.dart 與背景 isolate（BackgroundChecker.run）各寫一份；
/// 差別只在背景 isolate 沒有 WebView（flutter_inappwebview 不能跨 isolate），
/// 所以不接 webGet/webPost/webBytes，遇 CF 改走「通知使用者回 App 驗證」。
class BootServices {
  final AppDatabase db;
  final HttpService http;
  final SettingsService settings;
  final CustomSourceStore customStore;
  final SourceDefStore defStore;
  final SourceRegistry registry;

  BootServices({
    required this.db,
    required this.http,
    required this.settings,
    required this.customStore,
    required this.defStore,
    required this.registry,
  });
}

/// [webFetcher]：true（前景 App）＝把 CF fallback 接到隱藏 WebView；
/// false（背景 isolate）＝維持純 Dart HTTP。
Future<BootServices> bootstrapServices({bool webFetcher = true}) async {
  final http = HttpService();
  await http.loadPersisted();
  if (webFetcher) {
    // Cloudflare 會擋「非瀏覽器指紋」的請求 → 遇驗證時改走隱藏 WebView
    http.webGet = WebFetcher.instance.fetchHtml;
    http.webPost = WebFetcher.instance.postForm;
    http.webBytes = WebFetcher.instance.fetchBase64;
  }

  final settings = SettingsService();
  await settings.load();

  final customStore = CustomSourceStore();
  await customStore.load();

  final defStore = SourceDefStore();
  await defStore.load();

  final db = AppDatabase();
  final registry = SourceRegistry(http, customStore, defStore, settings);

  return BootServices(
    db: db,
    http: http,
    settings: settings,
    customStore: customStore,
    defStore: defStore,
    registry: registry,
  );
}