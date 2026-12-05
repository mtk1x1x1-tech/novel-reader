import 'dart:io' show Platform, SecurityContext;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show rootBundle;
import 'package:provider/provider.dart';
import 'package:workmanager/workmanager.dart';

import 'services/background_checker.dart';
import 'services/custom_source_store.dart';
import 'services/db.dart';
import 'services/download_manager.dart';
import 'services/http_service.dart';
import 'services/library_service.dart';
import 'services/settings.dart';
import 'services/source_def_store.dart';
import 'services/sync_service.dart';
import 'services/web_fetcher.dart';
import 'sources/source_registry.dart';
import 'ui/bookshelf_page.dart' show BookshelfPage, maybeSweepUpdates;
import 'ui/downloads_page.dart';
import 'ui/search_page.dart';

void main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await _installExtraCaCerts();

  final http = HttpService();
  await http.loadPersisted();
  // Cloudflare 會擋「非瀏覽器指紋」的請求 → 遇驗證時改走隱藏 WebView
  http.webGet = WebFetcher.instance.fetchHtml;
  http.webPost = WebFetcher.instance.postForm;
  http.webBytes = WebFetcher.instance.fetchBase64;

  final settings = SettingsService();
  await settings.load();

  final customStore = CustomSourceStore();
  await customStore.load();

  final defStore = SourceDefStore();
  await defStore.load();

  final db = AppDatabase();
  final registry = SourceRegistry(http, customStore, defStore, settings);

  // 同步設定（WebDAV 帳號／密碼存在加密儲存）在 App 啟動時就載完。
  // 以前是第一次開「雲端同步」頁才載入，UI 會先拿到預設空值，
  // 只要按到任何會儲存的按鈕，磁碟上已存的帳密就被空白覆蓋掉。
  final sync = SyncService(
    db: db,
    settings: settings,
    customStore: customStore,
    defStore: defStore,
  );
  await sync.load();

  if (Platform.isAndroid) {
    await Workmanager().initialize(callbackDispatcher);
    await BackgroundChecker.initNotifications();
    await BackgroundChecker.syncSchedule(SettingsSnapshot(
      bgUpdateCheck: settings.bgUpdateCheck,
      bgCheckHours: settings.bgCheckHours,
    ));
  }

  runApp(NovelReaderApp(
    http: http,
    settings: settings,
    customStore: customStore,
    defStore: defStore,
    db: db,
    registry: registry,
    sync: sync,
  ));
}

/// m.xsw.tw 的伺服器只送葉憑證、缺中繼憑證（Certum DV TLS G2 R39 CA）。
/// Android 的 Dart/BoringSSL 不會像瀏覽器一樣自動補抓（AIA），
/// 會直接 HandshakeException(CERTIFICATE_VERIFY_FAILED)。
/// 這裡把中繼憑證加入信任庫，讓鏈可以被完整驗證。
Future<void> _installExtraCaCerts() async {
  try {
    final data = await rootBundle.load('assets/certs/certum_dv_tls_g2_r39_ca.pem');
    SecurityContext.defaultContext
        .setTrustedCertificatesBytes(data.buffer.asUint8List());
  } catch (_) {
    // 憑證資產遺失時不擋 App 啟動（該站連線會失敗但不影響其他站）
  }
}

class NovelReaderApp extends StatelessWidget {
  final HttpService http;
  final SettingsService settings;
  final CustomSourceStore customStore;
  final SourceDefStore defStore;
  final AppDatabase db;
  final SourceRegistry registry;
  final SyncService sync;
  const NovelReaderApp({
    super.key,
    required this.http,
    required this.settings,
    required this.customStore,
    required this.defStore,
    required this.db,
    required this.registry,
    required this.sync,
  });

  @override
  Widget build(BuildContext context) {
    return MultiProvider(
      providers: [
        Provider<HttpService>.value(value: http),
        Provider<AppDatabase>.value(value: db),
        Provider<SourceRegistry>.value(value: registry),
        ChangeNotifierProvider<CustomSourceStore>.value(value: customStore),
        ChangeNotifierProvider<SourceDefStore>.value(value: defStore),
        ChangeNotifierProvider<SyncService>.value(value: sync),
        ChangeNotifierProvider<SettingsService>.value(value: settings),
        ChangeNotifierProvider<LibraryService>(
          create: (_) => LibraryService(db, settings)..load(),
        ),
        ChangeNotifierProvider<DownloadManager>(
          create: (_) => DownloadManager(db, registry, settings),
        ),
      ],
      child: MaterialApp(
        title: '追小說',
        debugShowCheckedModeBanner: false,
        theme: ThemeData(
          colorScheme: ColorScheme.fromSeed(seedColor: const Color(0xFF3F51B5)),
          useMaterial3: true,
        ),
        darkTheme: ThemeData(
          colorScheme: ColorScheme.fromSeed(
              seedColor: const Color(0xFF3F51B5), brightness: Brightness.dark),
          useMaterial3: true,
        ),
        home: const HomePage(),
      ),
    );
  }
}

class HomePage extends StatefulWidget {
  const HomePage({super.key});

  @override
  State<HomePage> createState() => _HomePageState();
}

class _HomePageState extends State<HomePage> with WidgetsBindingObserver {
  int _tab = 0;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  /// 回到前景時自動同步（有節流；未啟用時不會做事）
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) return;
    final sync = context.read<SyncService>();
    sync.autoSyncIfEnabled().then((_) {
      if (mounted) context.read<LibraryService>().load();
    });
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: SafeArea(
        bottom: false,
        child: IndexedStack(
          index: _tab,
          children: [
            const BookshelfPage(),
            SearchPage(active: _tab == 1),
            const DownloadsPage(),
          ],
        ),
      ),
      bottomNavigationBar: NavigationBar(
        selectedIndex: _tab,
        onDestinationSelected: (i) {
          setState(() => _tab = i);
          // 切到書架分頁時自動檢查更新（節流）
          if (i == 0) {
            WidgetsBinding.instance.addPostFrameCallback((_) {
              if (context.mounted) maybeSweepUpdates(context);
            });
          }
        },
        destinations: const [
          NavigationDestination(
            icon: Icon(Icons.library_books_outlined),
            selectedIcon: Icon(Icons.library_books),
            label: '書架',
          ),
          NavigationDestination(
            icon: Icon(Icons.travel_explore_outlined),
            selectedIcon: Icon(Icons.travel_explore),
            label: '探索',
          ),
          NavigationDestination(
            icon: Icon(Icons.download_outlined),
            selectedIcon: Icon(Icons.download),
            label: '下載',
          ),
        ],
      ),
    );
  }
}
