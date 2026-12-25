import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../services/cover_cache.dart';
import '../services/http_service.dart';
import '../services/settings.dart';

// 封面快取搬到 services/cover_cache.dart（服務層也要用），
// 這裡 re-export 讓既有 import 'widgets.dart' 的頁面不必改。
export '../services/cover_cache.dart';

/// 封面圖：走 HttpService（帶 cookie/UA，twkan 的圖有 Cloudflare 保護）。
/// - 支援手動封面的 `local:<檔名>`（存在 App 文件目錄）
/// - 相對網址自動補成絕對網址（[baseUrl]）
/// - 沒有封面或載入失敗 → 顯示 [GeneratedCover]（本地生成的文字封面；
///   可在設定 →「自動生成封面」關閉，關閉後顯示書本圖示）
class CoverImage extends StatefulWidget {
  final String? url;
  final String userAgent;

  /// 書源首頁，用來補相對封面網址
  final String? baseUrl;

  /// 生成封面用的書名／作者
  final String? title;
  final String? author;

  const CoverImage({
    super.key,
    this.url,
    this.userAgent = HttpService.desktopUa,
    this.baseUrl,
    this.title,
    this.author,
  });

  @override
  State<CoverImage> createState() => _CoverImageState();
}

class _CoverImageState extends State<CoverImage> {
  /// 同一個網址只建一次 Future（重建時不會閃一下轉圈）
  Future<Uint8List?>? _future;

  @override
  void initState() {
    super.initState();
    _syncFuture();
  }

  @override
  void didUpdateWidget(covariant CoverImage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.url != widget.url ||
        oldWidget.userAgent != widget.userAgent ||
        oldWidget.baseUrl != widget.baseUrl) {
      _syncFuture();
    }
  }

  void _syncFuture() {
    final url = resolveCoverUrl(widget.url, widget.baseUrl);
    _future = url == null ? null : _fetch(url);
  }

  Future<Uint8List?> _fetch(String url) async {
    // 1. 記憶體快取
    final cached = CoverDiskCache.memoryGet(url);
    if (cached != null) return cached;

    // 2. 正在進行的相同請求
    final pending = CoverDiskCache.pendingOf(url);
    if (pending != null) return pending;

    // 3. 新請求（本機檔案／磁碟 → 網路）
    final future = _doFetch(url);
    CoverDiskCache.setPending(url, future);
    try {
      return await future;
    } finally {
      CoverDiskCache.clearPending(url);
    }
  }

  Future<Uint8List?> _doFetch(String url) async {
    // 先把 provider 解析好（async gap 之後不再使用 BuildContext）
    final http = Provider.of<HttpService>(context, listen: false);

    // 手動封面：App 文件目錄裡的圖檔（不經網路）
    final localName = CoverDiskCache.localNameOf(url);
    if (localName != null) {
      final bytes = await CoverDiskCache.readLocal(localName);
      if (bytes != null) _remember(url, bytes);
      return bytes;
    }

    // 磁碟快取
    var bytes = await CoverDiskCache.read(url);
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
      // 404／防盜連／Cloudflare → 交給生成封面，不再顯示書本圖示
      return null;
    }
  }

  void _remember(String url, Uint8List bytes) {
    CoverDiskCache.memoryPut(url, bytes);
  }

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<Uint8List?>(
      future: _future,
      builder: (context, snap) {
        if (snap.hasData && snap.data != null && snap.data!.isNotEmpty) {
          return Image.memory(
            snap.data!,
            fit: BoxFit.cover,
            gaplessPlayback: true,
            errorBuilder: (_, _, _) => _fallback(),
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
        return _fallback();
      },
    );
  }

  Widget _fallback() {
    // 設定關閉「自動生成封面」時，退回單色書本圖示
    final generate = Provider.of<SettingsService>(context).autoCoverFill;
    if (!generate) {
      return Container(
        color: Theme.of(context).colorScheme.surfaceContainerHighest,
        child: const Icon(Icons.book, size: 36),
      );
    }
    return GeneratedCover(
      title: widget.title ?? '',
      author: widget.author,
      baseUrl: widget.baseUrl,
    );
  }
}

/// 一般確認對話框：「標題＋說明＋取消／確認」，按確認回傳 true。
///
/// 設定頁、書源管理頁等處原本各寫一份一模一樣的 AlertDialog，收斂成這支。
Future<bool> confirmDialog(
  BuildContext context, {
  required String title,
  required String message,
  String confirmLabel = '確認',
  String cancelLabel = '取消',
}) async {
  final ok = await showDialog<bool>(
    context: context,
    builder: (c) => AlertDialog(
      title: Text(title),
      content: Text(message),
      actions: [
        TextButton(
            onPressed: () => Navigator.pop(c, false), child: Text(cancelLabel)),
        FilledButton(
            onPressed: () => Navigator.pop(c, true), child: Text(confirmLabel)),
      ],
    ),
  );
  return ok ?? false;
}

/// 本地生成的文字封面：沒有封面圖時墊檔用。
///
/// 純本地繪製（不連網、不存檔、不佔空間）：
/// - 顏色由書名雜湊決定 → 同一本書永遠同色，書架看起來有一致性
/// - 書名自動縮字級、最多 4 行；底部放作者
/// - 左側加一條深色書脊，遠看像實體書
class GeneratedCover extends StatelessWidget {
  final String title;
  final String? author;

  /// 目前未使用，保留給未來依書源做配色差異
  final String? baseUrl;

  const GeneratedCover({
    super.key,
    required this.title,
    this.author,
    this.baseUrl,
  });

  /// FNV-1a 雜湊——與封面快取檔名共用同一份實作
  /// （[CoverDiskCache.fnv1a]），不再留第二份
  static int hashOf(String s) => CoverDiskCache.fnv1a(s);

  @override
  Widget build(BuildContext context) {
    final t = title.trim();
    final key = t.isEmpty ? (author ?? '?') : t;
    final h = (hashOf(key) % 360).toDouble();
    final top = HSLColor.fromAHSL(1, h, 0.42, 0.38).toColor();
    final bottom = HSLColor.fromAHSL(1, (h + 24) % 360, 0.48, 0.20).toColor();
    final spine = HSLColor.fromAHSL(1, (h + 12) % 360, 0.45, 0.14).toColor();

    if (t.isEmpty) {
      return Container(
        decoration: BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: [top, bottom],
          ),
        ),
        child: const Icon(Icons.book, size: 36, color: Colors.white70),
      );
    }

    return LayoutBuilder(
      builder: (context, constraints) {
        final w = constraints.maxWidth.isFinite ? constraints.maxWidth : 100.0;
        final len = t.runes.length;
        var size = w * 0.17;
        if (len > 6) size = w * 0.145;
        if (len > 12) size = w * 0.115;
        if (len > 20) size = w * 0.095;
        size = size.clamp(9.0, 26.0);
        final a = (author ?? '').trim();

        return Container(
          decoration: BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
              colors: [top, bottom],
            ),
          ),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Container(width: w * 0.055, color: spine),
              Expanded(
                child: Padding(
                  padding: EdgeInsets.fromLTRB(
                      w * 0.07, w * 0.10, w * 0.07, w * 0.07),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Expanded(
                        child: Align(
                          alignment: Alignment.topLeft,
                          child: Text(
                            t,
                            maxLines: 4,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              color: Colors.white,
                              fontSize: size,
                              height: 1.25,
                              fontWeight: FontWeight.w600,
                              shadows: const [
                                Shadow(
                                  color: Color(0x66000000),
                                  blurRadius: 3,
                                  offset: Offset(0, 1),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                      if (a.isNotEmpty)
                        Text(
                          a,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: Colors.white70,
                            fontSize: (size * 0.62).clamp(7.0, 12.0),
                          ),
                        ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}
