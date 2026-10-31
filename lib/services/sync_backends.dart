import 'dart:convert';
import 'dart:typed_data';

import 'package:http/http.dart' as http;

/// 同步的存放位置。之後要加 Google Drive 之類的後端，只要實作這個介面。
abstract class SyncBackend {
  /// 給 UI 顯示的名稱
  String get label;

  /// 讀取遠端檔案；不存在回傳 null
  Future<Uint8List?> download();

  /// 寫入遠端檔案
  Future<void> upload(Uint8List bytes);

  /// 測試連線（回傳可顯示的結果字串；失敗丟例外）
  Future<String> testConnection();
}

/// WebDAV（Nextcloud / Synology / 多數 NAS 與雲端硬碟都支援）
///
/// 只需要一個網址＋帳密，Android 與 iOS 的程式碼完全相同（純 HTTP）。
class WebDavBackend implements SyncBackend {
  final String baseUrl; // 例：https://cloud.example.com/remote.php/dav/files/me/novel/
  final String username;
  final String password;
  final String fileName;

  WebDavBackend({
    required String baseUrl,
    required this.username,
    required this.password,
    this.fileName = 'novel-sync.nsync',
  }) : baseUrl = baseUrl.trim().endsWith('/')
            ? baseUrl.trim()
            : '${baseUrl.trim()}/';

  @override
  String get label => 'WebDAV';

  Map<String, String> get _auth => {
        'Authorization':
            'Basic ${base64Encode(utf8.encode('$username:$password'))}',
      };

  String get fileUrl => '$baseUrl$fileName';

  void _checkConfig() {
    final uri = Uri.tryParse(baseUrl);
    if (uri == null || !uri.isScheme('http') && !uri.isScheme('https')) {
      throw const FormatException('WebDAV 網址必須是 http/https 的完整網址');
    }
  }

  @override
  Future<Uint8List?> download() async {
    _checkConfig();
    final res = await http.get(Uri.parse(fileUrl), headers: _auth).timeout(
          const Duration(seconds: 30),
        );
    if (res.statusCode == 200) return res.bodyBytes;
    if (res.statusCode == 404) return null;
    if (res.statusCode == 401 || res.statusCode == 403) {
      throw Exception('WebDAV 帳號或密碼錯誤（或沒有這個資料夾的權限）');
    }
    throw Exception('下載同步檔失敗：HTTP ${res.statusCode}');
  }

  /// 確保資料夾存在（已存在時多數伺服器回 405，視為正常）
  Future<void> _mkcol() async {
    final req = http.Request('MKCOL', Uri.parse(baseUrl))..headers.addAll(_auth);
    try {
      final streamed = await req.send().timeout(const Duration(seconds: 20));
      await streamed.stream.drain<void>();
    } catch (_) {
      // 不能建立就交給 PUT 回報
    }
  }

  @override
  Future<void> upload(Uint8List bytes) async {
    _checkConfig();
    await _mkcol();
    final res = await http
        .put(Uri.parse(fileUrl), headers: {..._auth}, body: bytes)
        .timeout(const Duration(seconds: 60));
    if (res.statusCode != 200 &&
        res.statusCode != 201 &&
        res.statusCode != 204) {
      if (res.statusCode == 401 || res.statusCode == 403) {
        throw Exception('WebDAV 帳號或密碼錯誤（或沒有寫入權限）');
      }
      if (res.statusCode == 409) {
        throw Exception('WebDAV 資料夾不存在，請確認網址（要以 / 結尾，且資料夾已建立）');
      }
      throw Exception('上傳同步檔失敗：HTTP ${res.statusCode}');
    }
  }

  @override
  Future<String> testConnection() async {
    _checkConfig();
    // 先看能不能讀（404 = 可以讀但還沒檔案，也算通）
    final existing = await download();
    // 再試寫入一個小檔案後刪掉
    final probeUrl = '$baseUrl.novelsync-probe';
    await _mkcol();
    final put = await http
        .put(Uri.parse(probeUrl),
            headers: {..._auth, 'Content-Type': 'text/plain'},
            body: utf8.encode('ok'))
        .timeout(const Duration(seconds: 30));
    if (put.statusCode != 200 && put.statusCode != 201 && put.statusCode != 204) {
      throw Exception('無法寫入這個資料夾：HTTP ${put.statusCode}');
    }
    try {
      await http.delete(Uri.parse(probeUrl), headers: _auth);
    } catch (_) {}
    return existing == null ? '連線成功（雲端還沒有同步檔，第一次同步會建立）' : '連線成功（已找到同步檔）';
  }
}
