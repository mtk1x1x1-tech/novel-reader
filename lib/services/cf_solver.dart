import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';

import 'http_service.dart';
import 'web_fetcher.dart';

/// Cloudflare 人機驗證頁。
///
/// 設計重點：
/// 1. WebView **不覆寫 UA**（用裝置原生 UA）。覆寫成 Chrome UA 會讓
///    Turnstile 察覺環境不一致而**不渲染勾選框**，變成永遠驗不過。
/// 2. 成敗只看「頁面本身」：驗證頁消失、載入到網站內容 → 通過。
///    不再用 Dart HTTP 實測當判斷（CF 對非瀏覽器指紋一定擋，
///    那正是「驗證已通過又跳回等待」的原因）。
/// 3. 遇到 Cloudflare 阻擋頁（非驗證頁）→ 明確告知，不再假裝成功。
class CfSolver {
  /// 回傳 true = 已通過驗證（WebView 已載入網站內容）
  static Future<bool> solve(
    BuildContext context,
    HttpService http, {
    required String url,
  }) async {
    final uri = Uri.parse(url);
    final base = '${uri.scheme}://${uri.host}/';
    final result = await Navigator.of(context, rootNavigator: true).push(
      MaterialPageRoute(
        fullscreenDialog: true,
        builder: (_) => _CfPage(baseUrl: base, http: http),
      ),
    );
    return result == true;
  }
}

class _CfPage extends StatefulWidget {
  final String baseUrl;
  final HttpService http;
  const _CfPage({required this.baseUrl, required this.http});

  @override
  State<_CfPage> createState() => _CfPageState();
}

/// 讀取頁面狀態：標題、可見文字、是否還在驗證頁。
///
/// `c` 的 selector 清單是 [HttpService.looksLikeCfChallengePage] 的
/// DOM 版 twin（HTML 字串版）——兩邊加減標記要一起改。
/// 差別：DOM 版直接 querySelector，不吃 id 屬性的引號格式差異。
const String _probeJs = r'''
(() => {
  try {
    var t = document.title || '';
    var b = document.body ? (document.body.innerText || '').slice(0, 300) : '';
    var c = !!document.querySelector(
      '#challenge-stage, #cf-challenge-running, #challenge-form, ' +
      '#challenge-body-text, .cf-browser-verification');
    return JSON.stringify({t: t, b: b, c: c});
  } catch (e) {
    return JSON.stringify({t: '', b: '', c: false});
  }
})()
''';

class _CfPageState extends State<_CfPage> {
  InAppWebViewController? _controller;
  Timer? _poll;
  Timer? _watchdog;
  bool _done = false;
  bool _checking = false;
  bool _loadedOnce = false;
  bool _blocked = false;
  bool _loadFailed = false;
  int _elapsed = 0;
  String _status = '正在開啟驗證頁…';
  String _pageNote = '';

  @override
  void initState() {
    super.initState();
    // WebView 至少回報過載入完成（onLoadStop）才算有回應；
    // 20 秒都沒有 → 明確告知，不再無限轉圈
    _watchdog = Timer(const Duration(seconds: 20), () {
      if (!mounted || _loadedOnce || _done) return;
      setState(() {
        _loadFailed = true;
        _status = '驗證頁載入逾時（20 秒沒有回應）。\n'
            '可能是網路不穩、網站目前不通，或 App 內建瀏覽器異常。\n'
            '請按「重新載入」；仍不行 → 設定 → 修復網頁元件；再不行 → 重新安裝 App。';
      });
    });
  }

  @override
  void dispose() {
    _poll?.cancel();
    _watchdog?.cancel();
    super.dispose();
  }

  void _startPolling() {
    _poll?.cancel();
    _poll = Timer.periodic(const Duration(milliseconds: 1500), (_) => _check());
  }

  Future<Map<String, dynamic>> _probe(InAppWebViewController c) async {
    final raw = await c.evaluateJavascript(source: _probeJs);
    final decoded = jsonDecode(raw?.toString() ?? '{}');
    return decoded is Map ? Map<String, dynamic>.from(decoded) : {};
  }

  Future<void> _check() async {
    if (_done || _checking) return;
    final c = _controller;
    if (c == null) return;
    _checking = true;
    try {
      _elapsed += 1500;
      final p = await _probe(c);
      if (_done) return;
      final title = (p['t'] ?? '').toString();
      final text = (p['b'] ?? '').toString();
      final challenge = p['c'] == true;
      final looked = '$title\n$text';

      // 1) Cloudflare 阻擋頁（不是驗證頁，點什麼都不會過）
      if (!challenge &&
          (HttpService.looksLikeBlockPage(looked) ||
              title.toLowerCase().contains('attention required') ||
              title.toLowerCase().contains('access denied'))) {
        _blocked = true;
        _poll?.cancel();
        if (mounted) {
          setState(() {
            _pageNote = text.trim();
            _status = '這個網站目前不對這個網路提供內容（Cloudflare 阻擋頁）。\n'
                '通常是短時間請求太多被暫時限制。請稍後（15～30 分鐘）按「重新載入」，'
                '或切換網路（WiFi ↔ 行動網路）再試。';
          });
        }
        return;
      }

      // 2) 還在驗證頁
      if (challenge) {
        if (mounted && _status != '等待驗證通過…') {
          setState(() => _status = '等待驗證通過…（若出現「確認您是真人」請點一下）');
        }
        if (_elapsed > 180000) {
          _poll?.cancel();
          if (mounted) Navigator.of(context).pop(false);
        }
        return;
      }

      // 3) 驗證頁已消失 → 網站內容載入完成
      if (_loadedOnce && text.trim().length > 120) {
        await _finish();
        return;
      }

      if (_elapsed > 180000) {
        _poll?.cancel();
        if (mounted) Navigator.of(context).pop(false);
      }
    } catch (_) {
      // 換頁中 evaluate 失敗，下一輪再試
    } finally {
      _checking = false;
    }
  }

  /// 把 cookie / UA 交給 HttpService，然後返回
  Future<void> _finish() async {
    if (_done) return;
    _done = true;
    _poll?.cancel();
    if (mounted) setState(() => _status = '驗證完成，正在返回…');
    try {
      widget.http.markCfVerified(widget.baseUrl);
      final cookies = await CookieManager.instance()
          .getCookies(url: WebUri(widget.baseUrl));
      final map = <String, String>{};
      for (final k in cookies) {
        map[k.name] = k.value;
      }
      if (map.isNotEmpty) widget.http.setCookies(widget.baseUrl, map);
      final ua = (await _controller
                  ?.evaluateJavascript(source: 'navigator.userAgent'))
              ?.toString() ??
          '';
      if (ua.isNotEmpty) widget.http.setHostUserAgent(widget.baseUrl, ua);
    } catch (_) {}
    if (mounted) Navigator.of(context).pop(true);
  }

  Future<void> _manual() async {
    if (_done) return;
    final c = _controller;
    if (c == null) return;
    try {
      final p = await _probe(c);
      if (p['c'] == true) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
            content: Text('還沒通過：請在頁面中完成「確認您是真人」，或稍等它自動跳轉'),
          ));
        }
        return;
      }
    } catch (_) {}
    await _finish();
  }

  void _reload() {
    setState(() {
      _blocked = false;
      _loadFailed = false;
      _loadedOnce = false;
      _elapsed = 0;
      _pageNote = '';
      _status = '重新載入中…';
    });
    _controller?.reload();
    _startPolling();
    _watchdog?.cancel();
    _watchdog = Timer(const Duration(seconds: 20), () {
      if (!mounted || _loadedOnce || _done) return;
      setState(() {
        _loadFailed = true;
        _status = '驗證頁載入逾時（20 秒沒有回應）。\n'
            '請按「重新載入」；仍不行 → 設定 → 修復網頁元件；再不行 → 重新安裝 App。';
      });
    });
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('Cloudflare 驗證'),
        actions: [
          if (_blocked || _loadFailed)
            TextButton(onPressed: _reload, child: const Text('重新載入'))
          else
            TextButton(onPressed: _manual, child: const Text('完成驗證')),
          IconButton(
            icon: const Icon(Icons.close),
            tooltip: '取消',
            onPressed: () => Navigator.of(context).pop(false),
          ),
        ],
      ),
      body: Column(
        children: [
          if (!_blocked && !_loadFailed) const LinearProgressIndicator(),
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 10, 12, 6),
            child: Column(
              children: [
                Text(
                  _status,
                  style: Theme.of(context).textTheme.bodyMedium,
                  textAlign: TextAlign.center,
                ),
                const SizedBox(height: 4),
                Text(
                  '通過後會自動返回，不需要手動按按鈕。',
                  style: Theme.of(context).textTheme.bodySmall,
                  textAlign: TextAlign.center,
                ),
                if (_pageNote.isNotEmpty)
                  Container(
                    margin: const EdgeInsets.only(top: 8),
                    padding: const EdgeInsets.all(8),
                    width: double.infinity,
                    color: Theme.of(context).colorScheme.surfaceContainerHighest,
                    child: Text(
                      '網站原文：${_pageNote.length > 200 ? '${_pageNote.substring(0, 200)}…' : _pageNote}',
                      style: Theme.of(context).textTheme.bodySmall,
                    ),
                  ),
              ],
            ),
          ),
          Expanded(
            child: InAppWebView(
              initialUrlRequest: URLRequest(url: WebUri(widget.baseUrl)),
              // 不要設定 userAgent：偽裝 UA 會讓 Turnstile 不顯示勾選框
              initialSettings: webViewSecuritySettings(
                supportZoom: false,
                disableContextMenu: true,
              ),
              onWebViewCreated: (controller) {
                _controller = controller;
              },
              // 只允許 http/https 導覽（Turnstile 也在 https iframe 內）
              shouldOverrideUrlLoading: allowOnlyWebNavigation,
              onLoadStop: (controller, url) {
                _loadedOnce = true;
                _watchdog?.cancel();
                if (_loadFailed) {
                  setState(() {
                    _loadFailed = false;
                    _status = '頁面已載入';
                  });
                }
                _startPolling();
              },
              onReceivedError: (controller, request, error) {
                // WebView 連線／憑證類錯誤 → 不再無限轉圈，顯示明確失敗狀態
                if (request.isForMainFrame == true) {
                  _poll?.cancel();
                  _watchdog?.cancel();
                  if (mounted) {
                    setState(() {
                      _loadFailed = true;
                      _status = '驗證頁載入失敗：${error.description}\n'
                          '請按「重新載入」；仍不行 → 設定 → 修復網頁元件；'
                          '再不行 → 重新安裝 App。';
                    });
                  }
                }
              },
            ),
          ),
        ],
      ),
    );
  }
}
