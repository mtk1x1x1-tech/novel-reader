// 診斷工具：驗證「握手失敗自動重試」對 m.xsw.tw 的效果。
// 模擬 HttpService._withRetry：連線層錯誤最多 3 次嘗試（300ms/600ms 退避）。
// 用法：cd D:\LAB\novel_reader && dart run tool/tls_probe.dart
import 'dart:convert';
import 'dart:io';

bool isTransient(Object e) {
  final s = e.toString().toLowerCase();
  return s.contains('handshakeexception') ||
      s.contains('connection terminated') ||
      s.contains('connection reset') ||
      s.contains('connection closed') ||
      s.contains('timed out') ||
      s.contains('timeout');
}

Future<String> fetchWithRetry(HttpClient client, String url) async {
  var attempt = 0;
  while (true) {
    try {
      final req = await client.getUrl(Uri.parse(url));
      final res = await req.close();
      return await res.transform(utf8.decoder).join();
    } catch (e) {
      attempt++;
      if (attempt >= 3 || !isTransient(e)) rethrow;
      await Future<void>.delayed(Duration(milliseconds: 300 * attempt));
    }
  }
}

Future<void> main() async {
  final data =
      await File('assets/certs/certum_dv_tls_g2_r39_ca.pem').readAsBytes();
  SecurityContext.defaultContext.setTrustedCertificatesBytes(data);

  const paths = [
    '/',
    '/hot.html',
    '/quanben.html',
    '/all.html',
    '/90175/',
    '/90175/page-1.html',
    '/90175/page-2.html',
    '/90175/1038101.html',
  ];

  var ok = 0, fail = 0;
  for (final path in paths) {
    final client = HttpClient(context: SecurityContext.defaultContext);
    client.userAgent =
        'Mozilla/5.0 (Linux; Android 14; Pixel 8) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/126.0.0.0 Mobile Safari/537.36';
    client.connectionTimeout = const Duration(seconds: 15);
    try {
      final body = await fetchWithRetry(client, 'https://m.xsw.tw$path');
      ok++;
      stdout.writeln('[OK] $path → 200，${body.length} 字元');
    } catch (e) {
      fail++;
      stdout.writeln('[FAIL] $path → ${e.toString().split('\n').first}');
    }
    client.close();
    await Future<void>.delayed(const Duration(milliseconds: 500));
  }
  stdout.writeln('--- 結果：$ok 成功 / $fail 失敗 ---');
}
