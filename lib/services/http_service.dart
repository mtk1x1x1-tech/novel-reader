import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:http/http.dart' as http;

import 'token_store.dart';

/// Cloudflare 驗證頁例外（需要 WebView 人機驗證後取得 cookie）
class CfChallengeException implements Exception {
  final String url;
  CfChallengeException(this.url);
  @override
  String toString() => '需要 Cloudflare 驗證：$url';
}

/// 一般網路例外（附原因，方便 UI 顯示）
class FetchException implements Exception {
  final String message;
  FetchException(this.message);
  @override
  String toString() => message;
}

/// 帶 cookie 與瀏覽器 UA 的 HTTP 客戶端。
/// 書源都是 UTF-8 為主，直接以 UTF-8 解碼（容錯模式）。
///
/// 憑證（cookie / 主機 UA）改用 [TokenStore] 加密保存，不再以明文放在偏好設定。
class HttpService {
  /// cookie 庫：host 後綴 -> (name -> value)：只存在記憶體，加密持久化
  final Map<String, Map<String, String>> _cookies = {};

  /// 主機專屬 UA 覆寫（cf_clearance 綁定 UA 字串）
  final Map<String, String> _hostUa = {};

  static const _kCookies = 'http_cookies';
  static const _kHostUa = 'http_host_ua';
  static const _kCfOk = 'http_cf_ok';

  /// 已經在 WebView 通過驗證的主機（有些站的放行 token 不是 cf_clearance）
  final Set<String> _cfOk = {};

  /// 單次回應大小上限（避免被超大回應拖垮記憶體）
  static const int maxBodyBytes = 5 * 1024 * 1024;

  /// 連線層錯誤自動重試（總共嘗試 [maxRetries] 次）。
  /// m.xsw.tw 自 2026-11 起會隨機切斷 TLS 握手（間歇性 HandshakeException：
  /// 路徑無關、新連線也會發生）。瀏覽器會自動重試所以看起來正常；
  /// App 過去一次失敗就直接報錯。只對「連線層」錯誤重試，HTTP 4xx/5xx 不重試。
  static const int maxRetries = 3;

  /// 判斷是否為值得重試的連線層錯誤（握手被切斷、連線重置、逾時）
  static bool _isTransientConnectionError(Object e) {
    final s = e.toString().toLowerCase();
    return s.contains('handshakeexception') ||
        s.contains('connection terminated') ||
        s.contains('connection reset') ||
        s.contains('connection closed') ||
        s.contains('timed out') ||
        s.contains('timeout');
  }

  /// 啟動時載入上次保存的憑證（加密儲存；Cloudflare cookie 長效，
  /// 不保存的話每次重開 App 都要重新驗證）
  Future<void> loadPersisted() async {
    await TokenStore.migrateLegacy();
    try {
      final cookiesJson = await TokenStore.read(_kCookies);
      if (cookiesJson != null) {
        final map = jsonDecode(cookiesJson) as Map<String, dynamic>;
        _cookies.clear();
        map.forEach((host, values) {
          _cookies[host] = Map<String, String>.from(values as Map);
        });
      }
      final uaJson = await TokenStore.read(_kHostUa);
      if (uaJson != null) {
        _hostUa.clear();
        _hostUa.addAll(Map<String, String>.from(jsonDecode(uaJson) as Map));
      }
      final okRaw = await TokenStore.read(_kCfOk);
      if (okRaw != null && okRaw.isNotEmpty) {
        _cfOk
          ..clear()
          ..addAll(okRaw.split('\u0001').where((s) => s.isNotEmpty));
      }
    } catch (_) {
      // 保存資料損毀就重新開始
    }
  }

  Future<void> _persist() async {
    await TokenStore.write(_kCookies, jsonEncode(_cookies));
    await TokenStore.write(_kHostUa, jsonEncode(_hostUa));
    await TokenStore.write(_kCfOk, _cfOk.join('\u0001'));
  }

  static const String desktopUa =
      'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/126.0.0.0 Safari/537.36';
  static const String mobileUa =
      'Mozilla/5.0 (Linux; Android 14; Pixel 8) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/126.0.0.0 Mobile Safari/537.36';

  final http.Client _client = http.Client();

  /// 遇到 Cloudflare 時改走「隱藏 WebView」（真瀏覽器指紋）抓頁面。
  /// 由 main.dart 接上 WebFetcher；純 Dart HTTP 客戶端的 TLS 指紋
  /// 跟瀏覽器不同，CF 會一直要求驗證，這條路才能真的拿到內容。
  Future<String> Function(String url)? webGet;
  Future<String> Function(String url, Map<String, String> form)? webPost;
  Future<String?> Function(String url)? webBytes;

  /// 由 CfSolver 呼叫：把 WebView 取得的 cookie 存進來
  void setCookies(String url, Map<String, String> cookies) {
    final host = Uri.parse(url).host;
    _cookies.putIfAbsent(host, () => {});
    _cookies[host]!.addAll(cookies);
    _persist();
  }

  /// 由 CfSolver 呼叫：標記該主機已通過驗證
  void markCfVerified(String url) {
    _cfOk.add(Uri.parse(url).host);
    _persist();
  }

  /// 由 CfSolver 呼叫：記住該主機通過 CF 驗證時的 UA
  void setHostUserAgent(String url, String ua) {
    _hostUa[Uri.parse(url).host] = ua;
    _persist();
  }

  /// 清掉某主機的 cookie / UA / 已驗證狀態（重新做 Cloudflare 驗證前、
  /// 或使用者刪除書源/要求清除通行資格時使用）
  void clearCookies(String url) => clearHostCredentials(Uri.parse(url).host);

  void clearHostCredentials(String host) {
    _cookies.remove(host);
    _hostUa.remove(host);
    _cfOk.remove(host);
    _persist();
  }

  /// 清除所有網站的通行資格
  Future<void> clearAllCredentials() async {
    _cookies.clear();
    _hostUa.clear();
    _cfOk.clear();
    await TokenStore.delete(_kCookies);
    await TokenStore.delete(_kHostUa);
    await TokenStore.delete(_kCfOk);
  }

  /// 這個主機是否還留著憑證（用來提示使用者）
  bool hasCredentialsFor(String host) =>
      _cookies.containsKey(host) ||
      _hostUa.containsKey(host) ||
      _cfOk.contains(host);

  String? _cookieHeaderFor(Uri uri) {
    final jar = <String, String>{};
    _cookies.forEach((host, values) {
      if (uri.host == host || uri.host.endsWith('.$host')) {
        jar.addAll(values);
      }
    });
    if (jar.isEmpty) return null;
    return jar.entries.map((e) => '${e.key}=${e.value}').join('; ');
  }

  void _storeSetCookies(http.BaseResponse res, Uri uri) {
    final raw = res.headers['set-cookie'];
    if (raw == null || raw.isEmpty) return;
    final jar = _cookies.putIfAbsent(uri.host, () => {});
    // 陽春解析：抓出 name=value 片段（cf 類 cookie 不含逗號，夠用）
    for (final m in RegExp(r'([^=,;\s]+)=([^;]*)').allMatches(raw)) {
      final name = m.group(1)!;
      final value = m.group(2)!.trim();
      if (name.toLowerCase() == 'path' ||
          name.toLowerCase() == 'domain' ||
          name.toLowerCase() == 'expires' ||
          name.toLowerCase() == 'samesite' ||
          name.toLowerCase() == 'max-age' ||
          name.toLowerCase() == 'secure' ||
          name.toLowerCase() == 'httponly') {
        continue;
      }
      jar[name] = value;
    }
  }

  Map<String, String> _baseHeaders(Uri uri,
      {String? userAgent, String? referer, String dest = 'document'}) {
    // 主機 UA 覆寫優先（CF 驗證後綁定 WebView UA）
    final ua = _hostUa[uri.host] ?? userAgent ?? desktopUa;
    final mobile = ua.contains('Android') ||
        ua.contains('Mobile') ||
        ua.contains('iPhone');
    return {
      'User-Agent': ua,
      'Accept':
          'text/html,application/xhtml+xml,application/xml;q=0.9,image/avif,image/webp,*/*;q=0.8',
      'Accept-Language': 'zh-TW,zh;q=0.9,en;q=0.6',
      // 以下標頭讓請求更像真正的 Chrome（Cloudflare 會參考這些做判斷，
      // 只帶 UA 很容易被判定為非瀏覽器而一直跳驗證）
      'sec-ch-ua':
          '"Chromium";v="126", "Google Chrome";v="126", "Not-A.Brand";v="99"',
      'sec-ch-ua-mobile': mobile ? '?1' : '?0',
      'sec-ch-ua-platform': mobile ? '"Android"' : '"Windows"',
      'Upgrade-Insecure-Requests': '1',
      'Sec-Fetch-Dest': dest,
      'Sec-Fetch-Mode': dest == 'image' ? 'no-cors' : 'navigate',
      'Sec-Fetch-Site': referer == null ? 'none' : 'same-origin',
      'Sec-Fetch-User': '?1',
      'Cache-Control': 'max-age=0',
      'Referer': ?referer,
      'Cookie': ?_cookieHeaderFor(uri),
    };
  }

  /// 有上限地讀取回應內容（避免超大回應吃光記憶體）
  Future<Uint8List> _readCapped(http.StreamedResponse res, int max) async {
    final declared = res.contentLength;
    if (declared != null && declared > max) {
      throw FetchException('回應過大（${(declared / 1024).round()} KB），已中止');
    }
    final builder = BytesBuilder(copy: false);
    await for (final chunk in res.stream) {
      builder.add(chunk);
      if (builder.length > max) {
        throw FetchException('回應過大（超過 ${max ~/ (1024 * 1024)} MB），已中止');
      }
    }
    return builder.takeBytes();
  }

  /// 送出請求的核心：[req] 自帶方法与標頭，這裡負責
  /// send → 有上限讀取 → 包成 [http.Response] → 收 Set-Cookie。
  ///
  /// [wrapConnectionError]：true 時連線層錯誤包成 FetchException('連線失敗：…')
  /// （HTML 路徑用）；false 時原樣抛出（二進位路徑要自己決定掉備援還是報錯）。
  /// [FetchException]（回應過大等語意明確的錯誤）兩種模式都直接 rethrow。
  Future<http.Response> _send(http.BaseRequest req, Uri uri,
      {bool wrapConnectionError = true}) async {
    try {
      final streamed = await _client.send(req);
      final bytes = await _readCapped(streamed, maxBodyBytes);
      final res = http.Response.bytes(bytes, streamed.statusCode,
          headers: streamed.headers, request: streamed.request);
      _storeSetCookies(res, uri);
      return res;
    } on FetchException {
      rethrow;
    } catch (e) {
      if (!wrapConnectionError) rethrow;
      throw FetchException('連線失敗：$e');
    }
  }

  /// Cloudflare 瀏覽器備援的收斂入口：有 clearance 且掛了對應的 WebView
  /// 擷取器才尝试；回傳的內容若仍是驗證頁／封鎖頁視同失敗（回 null）。
  /// [form] 不為 null 時走 webPost（POST 表單）。
  Future<String?> _webFallback(String url, {Map<String, String>? form}) async {
    final fb = form != null ? webPost : webGet;
    if (fb == null || !_hasClearance(url)) return null;
    try {
      final html = form != null
          ? await (fb as Future<String> Function(String, Map<String, String>))(url, form)
          : await (fb as Future<String> Function(String))(url);
      if (html.trim().isEmpty ||
          looksLikeBlockPage(html) ||
          _isCfChallenge(200, html)) {
        return null;
      }
      return html;
    } catch (_) {
      return null;
    }
  }

  /// 連線層錯誤自動重試：對 [op] 最多嘗試 [maxRetries] 次，
  /// 只重試 [_isTransientConnectionError]（握手被切斷／連線重置／逾時），
  /// 每次重試都是全新連線（client.send 本來就會重開），間隔 300ms → 800ms。
  Future<T> _withRetry<T>(Future<T> Function() op) async {
    var attempt = 0;
    while (true) {
      try {
        return await op();
      } on FetchException {
        rethrow; // 語意明確的錯誤（回應過大等）不重試
      } on CfChallengeException {
        rethrow; // 交給驗證流程
      } catch (e) {
        attempt++;
        if (attempt >= maxRetries || !_isTransientConnectionError(e)) rethrow;
        // 指數一點點退避就好：這種隨機切斷通常下一次就過
        await Future<void>.delayed(Duration(milliseconds: 300 * attempt));
      }
    }
  }

  /// GET 回傳解碼後的 HTML；遇到 Cloudflare challenge 時先改走隱藏 WebView，
  /// 連瀏覽器都被擋才拋出 [CfChallengeException]
  Future<String> get(String url,
      {String? userAgent, String? referer, bool detectCf = true}) async {
    return _withRetry(() => _getOnce(url,
        userAgent: userAgent, referer: referer, detectCf: detectCf));
  }

  Future<String> _getOnce(String url,
      {String? userAgent, String? referer, bool detectCf = true}) async {
    final uri = Uri.parse(url);
    final req = http.Request('GET', uri)
      ..headers.addAll(_baseHeaders(uri, userAgent: userAgent, referer: referer));
    final res = await _send(req, uri);
    final body = utf8.decode(res.bodyBytes, allowMalformed: true);
    if (detectCf && _isCfChallenge(res.statusCode, body)) {
      final viaWeb = await _webFallback(url);
      if (viaWeb != null) return viaWeb;
      throw CfChallengeException(url);
    }
    if (res.statusCode != 200) {
      throw FetchException('HTTP ${res.statusCode}');
    }
    return body;
  }

  /// 是否已取得 CF 放行（沒有就別讓瀏覽器白跑一趟，直接開驗證頁）
  bool _hasClearance(String url) {
    final host = Uri.parse(url).host;
    if (_cfOk.contains(host)) return true;
    var found = false;
    _cookies.forEach((h, v) {
      if ((host == h || host.endsWith('.$h')) && v.containsKey('cf_clearance')) {
        found = true;
      }
    });
    return found;
  }

  /// 下載二進位（封面圖）。CF 主機改用瀏覽器抓。
  Future<Uint8List> getBytes(String url, {String? userAgent}) {
    return _withRetry(() => _getBytesOnce(url, userAgent: userAgent));
  }

  Future<Uint8List> _getBytesOnce(String url, {String? userAgent}) async {
    try {
      final uri = Uri.parse(url);
      final req = http.Request('GET', uri)
        ..headers.addAll(_baseHeaders(uri, userAgent: userAgent, dest: 'image'));
      final res = await _send(req, uri, wrapConnectionError: false);
      if (res.statusCode == 200 && res.bodyBytes.isNotEmpty) {
        return res.bodyBytes;
      }
    } on FetchException {
      rethrow;
    } catch (_) {
      // 掉到下面的瀏覽器備援
    }
    final fb = webBytes;
    if (fb != null && _hasClearance(url)) {
      try {
        final b64 = await fb(url);
        if (b64 != null && b64.isNotEmpty) {
          final bytes = base64Decode(b64);
          if (bytes.length <= maxBodyBytes) return bytes;
        }
      } catch (_) {}
    }
    throw FetchException('封面下載失敗');
  }

  /// POST 表單（搜尋用）
  Future<String> postForm(
    String url,
    Map<String, String> form, {
    String? userAgent,
    String? referer,
    bool detectCf = true,
  }) {
    return _withRetry(() => _postFormOnce(url, form,
        userAgent: userAgent, referer: referer, detectCf: detectCf));
  }

  Future<String> _postFormOnce(
    String url,
    Map<String, String> form, {
    String? userAgent,
    String? referer,
    bool detectCf = true,
  }) async {
    final uri = Uri.parse(url);
    final req = http.Request('POST', uri)
      ..headers.addAll(_baseHeaders(uri, userAgent: userAgent, referer: referer))
      ..headers['Content-Type'] = 'application/x-www-form-urlencoded';
    req.bodyFields = form;
    final res = await _send(req, uri);
    final body = utf8.decode(res.bodyBytes, allowMalformed: true);
    if (detectCf && _isCfChallenge(res.statusCode, body)) {
      final viaWeb = await _webFallback(url, form: form);
      if (viaWeb != null) return viaWeb;
      throw CfChallengeException(url);
    }
    if (res.statusCode != 200) {
      throw FetchException('HTTP ${res.statusCode}');
    }
    return body;
  }

  /// 頁面內容是否為「Cloudflare 驗證中」畫面。
  /// 只認驗證頁獨有的標記，避免把已通過頁面裡的 CF 腳本誤判。
  ///
  /// 這是全 App 唯一的「HTML 內容判定」入口：[HttpService._isCfChallenge]
  /// 的 403/503 分支、custom_parse 的自訂書源、cf_solver 的 DOM 探針
  /// （[_probeJs]，本函式的 DOM 版 twin）都以這裡的標記為準。
  /// 加標記前先想清楚：已通過驗證的頁面會不會也出現該字串？
  static bool looksLikeCfChallengePage(String body) {
    return body.contains('_cf_chl_opt') ||
        body.contains('id="challenge-stage"') ||
        body.contains('id="challenge-running"') ||
        body.contains('id="cf-challenge-running"') ||
        body.contains('id="challenge-form"') ||
        body.contains('cf-browser-verification') ||
        body.contains('challenge-platform') ||
        body.contains('challenges.cloudflare.com') ||
        body.contains('<title>Just a moment');
  }

  /// Cloudflare 封鎖頁（不是驗證頁；有沒有通過驗證都不會放行）
  static bool looksLikeBlockPage(String body) {
    final b = body.toLowerCase();
    return b.contains('sorry, you have been blocked') ||
        b.contains('error 1020') ||
        b.contains('error 1015') ||
        b.contains('cf-error-details') ||
        b.contains('you are being rate limited') ||
        (b.contains('access denied') && b.contains('cloudflare'));
  }

  /// 判斷是否為 Cloudflare 驗證頁（HTTP 路徑用）。
  /// 內容標記統一由 [looksLikeCfChallengePage] 負責；這裡只有兩層：
  /// 1. 403/503 → 有任何驗證標記就算（狀態碼已是強訊號）
  /// 2. 其他狀態碼 → 严格 200-only 分支：兩個標記**同時**出現才算。
  ///    放寬會讓已通過頁面（內嵌 CF 腳本／Turnstile）誤判 → 白開驗證頁。
  static bool _isCfChallenge(int status, String body) {
    if ((status == 403 || status == 503) && looksLikeCfChallengePage(body)) {
      return true;
    }
    return body.contains('Just a moment...') &&
        body.contains('challenges.cloudflare.com');
  }

  void close() => _client.close();
}
