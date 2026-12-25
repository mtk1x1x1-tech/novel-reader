import 'dart:io';
import 'dart:typed_data';

import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

/// 把書源給的封面網址補成可以直接下載的絕對網址。
///
/// 內建書源的詳情頁常直接回 `img.src`（例如 `/files/cover/12.jpg`），
/// 這種相對網址拿去抓一定失敗，看起來就像「這本書沒有封面」。
String? resolveCoverUrl(String? url, String? baseUrl) {
  if (url == null) return null;
  final u = url.trim();
  if (u.isEmpty || u.startsWith('data:')) return null;
  if (u.startsWith('//')) return 'https:$u';
  if (u.startsWith('http')) return u;
  if (u.startsWith('/') && baseUrl != null) {
    final b = Uri.tryParse(baseUrl);
    if (b != null && b.host.isNotEmpty) {
      return '${b.scheme.isEmpty ? 'https' : b.scheme}://${b.host}$u';
    }
  }
  return u;
}

/// 封面磁碟快取：記憶體 LRU → 磁碟檔案 → 網路。
/// App 重啟後封面不必重抓（省流量、書架秒開）。
///
/// 另外負責「手動設定的封面」：
/// - 使用者從相簿選的圖存在 `文件目錄/covers/`（不受「清除快取」影響）
/// - 書本 `cover_url` 會記成 `local:<檔名>`
class CoverDiskCache {
  CoverDiskCache._();

  static Directory? _dir;
  static bool _pruned = false;

  /// 磁碟上最多保留幾個網路封面檔（超出時刪最舊的）
  static const int maxFiles = 300;

  /// 本機封面（使用者自己選的圖）在 `cover_url` 裡的前綴
  static const String localPrefix = 'local:';

  static Future<Directory> _ensureDir() async {
    if (_dir != null) return _dir!;
    final docs = await getApplicationDocumentsDirectory();
    final d = Directory(p.join(docs.path, 'cover_cache'));
    if (!d.existsSync()) d.createSync(recursive: true);
    _dir = d;
    return d;
  }

  /// FNV-1a 64bit 雜湊——全專案只有這一份
  /// （封面快取檔名與 ui/widgets.dart 的生成封面配色都用它）
  static int fnv1a(String s) {
    var hash = 0xcbf29ce484222325;
    for (var i = 0; i < s.length; i++) {
      hash ^= s.codeUnitAt(i);
      hash = (hash * 0x100000001b3) & 0xFFFFFFFFFFFFFFFF;
    }
    return hash;
  }

  /// 網址 → 穩定的檔名（跨重啟一致）
  static String fileName(String url) =>
      fnv1a(url).toRadixString(16).padLeft(16, '0');

  static Future<Uint8List?> read(String url) async {
    try {
      final dir = await _ensureDir();
      final f = File(p.join(dir.path, fileName(url)));
      if (!f.existsSync()) return null;
      final bytes = await f.readAsBytes();
      return bytes.isEmpty ? null : bytes;
    } catch (_) {
      return null;
    }
  }

  static Future<void> write(String url, Uint8List bytes) async {
    try {
      if (bytes.isEmpty || bytes.length > 3 * 1024 * 1024) return;
      final dir = await _ensureDir();
      final f = File(p.join(dir.path, fileName(url)));
      await f.writeAsBytes(bytes, flush: true);
      _prune(dir);
    } catch (_) {
      // 快取寫失敗不影響功能
    }
  }

  /// 超過上限刪最舊的（每次 App 生命週期只清一次）
  static void _prune(Directory dir) {
    if (_pruned) return;
    _pruned = true;
    try {
      final files = dir
          .listSync()
          .whereType<File>()
          .where((f) => f.lengthSync() > 0)
          .toList();
      if (files.length <= maxFiles) return;
      files.sort((a, b) =>
          a.lastModifiedSync().compareTo(b.lastModifiedSync()));
      for (final f in files.take(files.length - maxFiles)) {
        try {
          f.deleteSync();
        } catch (_) {}
      }
    } catch (_) {}
  }

  /// 「清除快取」等功能可用：刪掉整個「網路封面」快取目錄。
  /// 不會動到手動設定的封面（covers/）。
  static Future<void> clear() async {
    try {
      final dir = await _ensureDir();
      if (dir.existsSync()) await dir.delete(recursive: true);
      _dir = null;
      _pruned = false;
      _memCache.clear();
      _pending.clear();
    } catch (_) {}
  }

  // ---- 記憶體 LRU（封面元件用）與進行中去重 ----
  static final Map<String, Uint8List> _memCache = {};
  static const int maxMemCacheSize = 50;
  static final Map<String, Future<Uint8List?>> _pending = {};

  static Uint8List? memoryGet(String url) => _memCache[url];

  /// 換掉／刪掉封面時清掉記憶體快取，否則同一張圖還會留在畫面上
  static void forget(String url) {
    _memCache.remove(url);
  }

  static void memoryPut(String url, Uint8List bytes) {
    if (_memCache.containsKey(url)) _memCache.remove(url);
    _memCache[url] = bytes;
    while (_memCache.length > maxMemCacheSize) {
      _memCache.remove(_memCache.keys.first);
    }
  }

  static Future<Uint8List?>? pendingOf(String url) => _pending[url];

  static void setPending(String url, Future<Uint8List?> future) {
    _pending[url] = future;
  }

  static void clearPending(String url) {
    _pending.remove(url);
  }

  // ---- 手動封面（使用者自己選的圖） ----

  static Directory? _coversDir;

  static Future<Directory> _ensureCoversDir() async {
    if (_coversDir != null) return _coversDir!;
    final docs = await getApplicationDocumentsDirectory();
    final d = Directory(p.join(docs.path, 'covers'));
    if (!d.existsSync()) d.createSync(recursive: true);
    _coversDir = d;
    return d;
  }

  /// 存一張本機封面，回傳檔名（`cover_url` 要記成 `local:<檔名>`）
  static Future<String> saveLocal(int bookId, Uint8List bytes) async {
    final dir = await _ensureCoversDir();
    final name = 'book_${bookId}_${DateTime.now().millisecondsSinceEpoch}.img';
    await File(p.join(dir.path, name)).writeAsBytes(bytes, flush: true);
    return name;
  }

  static Future<Uint8List?> readLocal(String name) async {
    try {
      final dir = await _ensureCoversDir();
      final f = File(p.join(dir.path, name));
      if (!f.existsSync()) return null;
      final bytes = await f.readAsBytes();
      return bytes.isEmpty ? null : bytes;
    } catch (_) {
      return null;
    }
  }

  static Future<bool> localExists(String name) async {
    try {
      final dir = await _ensureCoversDir();
      return File(p.join(dir.path, name)).existsSync();
    } catch (_) {
      return false;
    }
  }

  static Future<void> deleteLocal(String name) async {
    try {
      final dir = await _ensureCoversDir();
      final f = File(p.join(dir.path, name));
      if (f.existsSync()) await f.delete();
    } catch (_) {}
  }

  /// `local:<檔名>` → 檔名；不是本機封面就回傳 null
  static String? localNameOf(String? url) {
    if (url == null || !url.startsWith(localPrefix)) return null;
    final name = url.substring(localPrefix.length).trim();
    return name.isEmpty ? null : name;
  }
}
