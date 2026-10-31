import 'dart:async';
import 'dart:convert';

import 'package:flutter_inappwebview/flutter_inappwebview.dart';

import 'http_service.dart';

/// 隱藏／可見 WebView 共用的安全設定：
/// - 關閉本機檔案與 content:// 存取
/// - 混合內容（http 子資源）一律不允許
/// - 開啟 Safe Browsing、關閉遠端偵錯
InAppWebViewSettings webViewSecuritySettings({
  bool supportZoom = true,
  bool disableContextMenu = false,
}) =>
    InAppWebViewSettings(
      javaScriptEnabled: true,
      thirdPartyCookiesEnabled: true,
      sharedCookiesEnabled: true,
      domStorageEnabled: true,
      allowFileAccess: false,
      allowContentAccess: false,
      allowFileAccessFromFileURLs: false,
      allowUniversalAccessFromFileURLs: false,
      mixedContentMode: MixedContentMode.MIXED_CONTENT_NEVER_ALLOW,
      safeBrowsingEnabled: true,
      isInspectable: false,
      useShouldOverrideUrlLoading: true,
      supportZoom: supportZoom,
      disableContextMenu: disableContextMenu,
    );

/// 只允許 http/https 的導覽；其他 scheme 一律取消
/// （避免遠端頁面把 App 導去 file://、intent://、content://、javascript:）
Future<NavigationActionPolicy?> allowOnlyWebNavigation(
    InAppWebViewController controller, NavigationAction action) async {
  final u = action.request.url;
  if (u == null) return NavigationActionPolicy.CANCEL;
  final scheme = u.scheme.toLowerCase();
  if (scheme == 'http' || scheme == 'https' || scheme == 'about') {
    return NavigationActionPolicy.ALLOW;
  }
  return NavigationActionPolicy.CANCEL;
}

/// 單一頁面 HTML 的大小上限（超過視為異常，中止）
const int maxHtmlChars = 8 * 1024 * 1024;

/// 用隱藏的（headless）WebView 抓頁面。
///
/// 為什麼要這樣做：
/// Cloudflare 的機器人判定不只看 cookie，還會看 **TLS / 瀏覽器指紋**。
/// App 內用 Dart 的 HTTP 客戶端（BoringSSL）請求時，指紋跟瀏覽器不同，
/// 就算帶著正確的 cf_clearance 也常被再要求驗證一次（就是「驗證已通過又跳回等待」）。
/// 走真正的 WebView 抓頁面就沒有這個問題，而且 cookie 與驗證頁共用同一份。
///
/// 另外，帶 `; wv` 的 WebView UA 會被 Turnstile 當成可疑環境 →
/// 所以驗證頁與這裡都**不覆寫 UA**，使用裝置原生的 WebView UA。
class WebFetcher {
  WebFetcher._();
  static final WebFetcher instance = WebFetcher._();

  HeadlessInAppWebView? _headless;
  InAppWebViewController? _ctl;
  Future<void>? _starting;

  /// 依序執行（同時只跑一個 WebView 任務，避免互相搶畫面）
  Future<void> _tail = Future.value();

  Future<T> _serial<T>(Future<T> Function() job) {
    final out = Completer<T>();
    _tail = _tail.then((_) async {
      try {
        out.complete(await job());
      } catch (e, s) {
        out.completeError(e, s);
      }
    });
    return out.future;
  }

  Future<InAppWebViewController> _ensure() async {
    final ready = _ctl;
    if (ready != null) return ready;
    _starting ??= _start();
    await _starting;
    final c = _ctl;
    if (c == null) throw StateError('無法啟動內建瀏覽器');
    return c;
  }

  Future<void> _start() async {
    final web = HeadlessInAppWebView(
      initialUrlRequest: URLRequest(url: WebUri('about:blank')),
      initialSettings: webViewSecuritySettings(),
      onWebViewCreated: (c) => _ctl = c,
      shouldOverrideUrlLoading: allowOnlyWebNavigation,
    );
    _headless = web;
    await web.run();
    for (var i = 0; i < 50 && _ctl == null; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }
  }

  /// 檢查 HTML 大小，避免超大頁面吃光記憶體
  String _checked(String html) {
    if (html.length > maxHtmlChars) {
      throw StateError('頁面過大（超過 ${maxHtmlChars ~/ (1024 * 1024)} MB），已中止');
    }
    return html;
  }

  /// 用瀏覽器載入頁面並取回完整 HTML
  Future<String> fetchHtml(
    String url, {
    Duration timeout = const Duration(seconds: 30),
  }) {
    return _serial(() async {
      final c = await _ensure();
      final target = Uri.parse(url);
      // 標記目前這份文件，用來確認「真的換到新頁面」了（避免讀到上一頁的 DOM）
      try {
        await c.evaluateJavascript(source: "window.__nrOld = 1");
      } catch (_) {}
      try {
        await c.loadUrl(urlRequest: URLRequest(url: WebUri(url)));
      } catch (e) {
        throw StateError('瀏覽器載入失敗：$e');
      }
      final deadline = DateTime.now().add(timeout);
      String html = '';
      while (DateTime.now().isBefore(deadline)) {
        await Future<void>.delayed(const Duration(milliseconds: 300));
        try {
          final state = (await c.evaluateJavascript(
                source: "document.readyState + '\u0001' + location.href + "
                    "'\u0001' + (window.__nrOld === 1 ? 'old' : 'new')",
              ))
                  ?.toString() ??
              '';
          final parts = state.split('\u0001');
          if (parts.length < 3) continue;
          if (parts[0] != 'complete') continue;
          if (parts[2] == 'old') continue; // 還停在舊頁面
          final href = Uri.tryParse(parts[1]);
          if (href == null) continue;
          // 允許站內轉址（http/https 互轉也算），但不要抓到別的網站
          if (href.host.replaceFirst('www.', '') !=
              target.host.replaceFirst('www.', '')) {
            continue;
          }
          html = (await c.evaluateJavascript(
                source: 'document.documentElement.outerHTML',
              ))
                  ?.toString() ??
              '';
          if (html.length > 200) return _checked(html);
        } catch (_) {
          // 頁面正在換頁時 evaluate 會失敗，下一輪再試
        }
      }
      if (html.length > 200) return _checked(html);
      throw TimeoutException('頁面載入逾時');
    });
  }

  /// 確保目前頁面在同一個網站（JS fetch 才不會被 CORS 擋）
  Future<void> _ensureOrigin(InAppWebViewController c, String url) async {
    final uri = Uri.parse(url);
    final origin = '${uri.scheme}://${uri.host}/';
    final cur =
        (await c.evaluateJavascript(source: 'location.href'))?.toString() ?? '';
    if (cur.startsWith(origin)) return;
    await c.loadUrl(urlRequest: URLRequest(url: WebUri(origin)));
    final deadline = DateTime.now().add(const Duration(seconds: 25));
    while (DateTime.now().isBefore(deadline)) {
      await Future<void>.delayed(const Duration(milliseconds: 300));
      final st = (await c.evaluateJavascript(source: 'document.readyState'))
              ?.toString() ??
          '';
      if (st == 'complete') return;
    }
  }

  /// 用瀏覽器發 POST 表單（例如 twkan 的目錄 AJAX）並取回回應文字
  Future<String> postForm(
    String url,
    Map<String, String> form, {
    Duration timeout = const Duration(seconds: 30),
  }) {
    return _serial(() async {
      final c = await _ensure();
      await _ensureOrigin(c, url);

      final encoded = form.entries
          .map((e) =>
              '${Uri.encodeQueryComponent(e.key)}=${Uri.encodeQueryComponent(e.value)}')
          .join('&');
      final js = '''
        const r = await fetch(${jsonEncode(url)}, {
          method: 'POST',
          headers: {'Content-Type': 'application/x-www-form-urlencoded; charset=UTF-8'},
          body: ${jsonEncode(encoded)},
          credentials: 'include',
        });
        return await r.text();
      ''';
      try {
        final res = await c
            .callAsyncJavaScript(functionBody: js, arguments: const {})
            .timeout(timeout);
        return res?.toString() ?? '';
      } catch (e) {
        throw StateError('瀏覽器 POST 失敗：$e');
      }
    });
  }

  /// 用瀏覽器抓二進位（封面圖），回傳 base64
  Future<String?> fetchBase64(
    String url, {
    Duration timeout = const Duration(seconds: 30),
  }) {
    return _serial(() async {
      final c = await _ensure();
      await _ensureOrigin(c, url);
      final js = '''
        const r = await fetch(${jsonEncode(url)}, {credentials: 'include'});
        if (!r.ok) return '';
        const declared = Number(r.headers.get('content-length') || '0');
        if (declared > ${HttpService.maxBodyBytes}) return '';
        const buf = await r.arrayBuffer();
        if (buf.byteLength > ${HttpService.maxBodyBytes}) return '';
        const bytes = new Uint8Array(buf);
        let bin = '';
        const chunk = 0x8000;
        for (let i = 0; i < bytes.length; i += chunk) {
          bin += String.fromCharCode.apply(null, bytes.subarray(i, i + chunk));
        }
        return btoa(bin);
      ''';
      try {
        final res = await c
            .callAsyncJavaScript(functionBody: js, arguments: const {})
            .timeout(timeout);
        final s = res?.toString() ?? '';
        if (s.isEmpty) return null;
        // base64 約為原始大小的 1.33 倍，這裡再擋一次
        if (s.length > (HttpService.maxBodyBytes * 4 ~/ 3)) return null;
        return s;
      } catch (_) {
        return null;
      }
    });
  }

  void dispose() {
    try {
      _headless?.dispose();
    } catch (_) {}
    _headless = null;
    _ctl = null;
  }
}
