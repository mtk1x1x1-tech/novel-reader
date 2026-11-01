import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:provider/provider.dart';

import '../services/http_service.dart';

/// 封面磁碟快取：記憶體 LRU → 磁碟檔案 → 網路。
/// App 重啟後封面不必重抓（省流量、書架秒開）。
class CoverDiskCache {
  CoverDiskCache._();

  static Directory? _dir;
  static bool _pruned = false;

  /// 磁碟上最多保留幾個封面檔（超出時刪最舊的）
  static const int maxFiles = 300;

  static Future<Directory> _ensureDir() async {
    if (_dir != null) return _dir!;
    final docs = await getApplicationDocumentsDirectory();
    final d = Directory(p.join(docs.path, 'cover_cache'));
    if (!d.existsSync()) d.createSync(recursive: true);
    _dir = d;
    return d;
  }

  /// 網址 → 穩定的檔名（FNV-1a 64bit，跨重啟一致）
  static String fileName(String url) {
    var hash = 0xcbf29ce484222325;
    for (var i = 0; i < url.length; i++) {
      hash ^= url.codeUnitAt(i);
      hash = (hash * 0x100000001b3) & 0xFFFFFFFFFFFFFFFF;
    }
    return hash.toRadixString(16).padLeft(16, '0');
  }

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

  /// 「清除快取」等功能可用：刪掉整個封面快取目錄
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

  // 記憶體 LRU（沿用原本的上限）與進行中去重
  static final Map<String, Uint8List> _memCache = {};
  static const _maxMemCacheSize = 50;
  static final Map<String, Future<Uint8List?>> _pending = {};
}

/// 封面圖：走 HttpService（帶 cookie/UA，twkan 的圖有 Cloudflare 保護）
class CoverImage extends StatefulWidget {
  final String? url;
  final String userAgent;
  const CoverImage({super.key, this.url, this.userAgent = HttpService.desktopUa});

  @override
  State<CoverImage> createState() => _CoverImageState();
}

class _CoverImageState extends State<CoverImage> {
  Future<Uint8List?> _fetch() async {
    final url = widget.url;
    if (url == null || url.isEmpty) return null;

    // 1. 記憶體快取
    final cached = CoverDiskCache._memCache[url];
    if (cached != null) return cached;

    // 2. 正在進行的相同請求
    if (CoverDiskCache._pending.containsKey(url)) {
      return CoverDiskCache._pending[url]!;
    }

    // 3. 新請求（磁碟 → 網路）
    final future = _doFetch(url);
    CoverDiskCache._pending[url] = future;
    try {
      return await future;
    } finally {
      CoverDiskCache._pending.remove(url);
    }
  }

  Future<Uint8List?> _doFetch(String url) async {
    Uint8List? bytes;

    // 先把 provider 解析好（async gap 之後不再使用 BuildContext）
    final http = Provider.of<HttpService>(context, listen: false);

    // 磁碟快取
    bytes = await CoverDiskCache.read(url);
    if (bytes != null) {
      _remember(url, bytes);
      return bytes;
    }

    try {
      bytes = await http.getBytes(url, userAgent: widget.userAgent);
      _remember(url, bytes);
      // 背景寫入磁碟（不阻塞 UI）
      CoverDiskCache.write(url, bytes);
      return bytes;
    } catch (_) {
      return null;
    }
  }

  void _remember(String url, Uint8List bytes) {
    final cache = CoverDiskCache._memCache;
    if (cache.containsKey(url)) cache.remove(url);
    cache[url] = bytes;
    while (cache.length > CoverDiskCache._maxMemCacheSize) {
      cache.remove(cache.keys.first);
    }
  }

  @override
  Widget build(BuildContext context) {
    final url = widget.url;
    // 同一個 URL 在同一個 widget 生命週期內只建一次 Future
    return FutureBuilder<Uint8List?>(
      future: url == null || url.isEmpty ? null : _fetch(),
      builder: (context, snap) {
        if (snap.hasData && snap.data != null && snap.data!.isNotEmpty) {
          return Image.memory(
            snap.data!,
            fit: BoxFit.cover,
            gaplessPlayback: true,
            errorBuilder: (_, _, _) => _placeholder(),
          );
        }
        if (snap.connectionState == ConnectionState.waiting) {
          return Container(
            color: Theme.of(context).colorScheme.surfaceContainerHighest,
            child: const Center(
              child: SizedBox(
                width: 20,
                height: 20,
                child: CircularProgressIndicator(strokeWidth: 2),
              ),
            ),
          );
        }
        return _placeholder();
      },
    );
  }

  Widget _placeholder() => Container(
        color: Theme.of(context).colorScheme.surfaceContainerHighest,
        child: const Icon(Icons.book, size: 36),
      );
}
