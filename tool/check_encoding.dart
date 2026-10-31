// 檢查專案裡的文字檔是否為「合法 UTF-8」，並列出帶 BOM 的檔案。
//
// 為什麼需要：Flutter 的 SwiftPackageManagerGitignoreMigration 會讀 `.gitignore`，
// 只要是非 UTF-8，`flutter build ios` 會直接崩潰。
//
// 用法：dart tool/check_encoding.dart .        （CI 與本機都可用）
// 結束碼：0 = 全部合法，1 = 有問題
import 'dart:convert';
import 'dart:io';

const _skipExt = [
  '.png', '.jpg', '.jpeg', '.gif', '.ico', '.ttf', '.otf', '.so', '.jar',
  '.jks', '.keystore', '.zip', '.png', '.webp',
];

void main(List<String> args) {
  final root = args.isEmpty ? '.' : args[0];
  final res = Process.runSync('git', ['ls-files'], workingDirectory: root);
  if (res.exitCode != 0) {
    stderr.writeln('git ls-files 失敗（不是 git repo？）：${res.stderr}');
    exit(2);
  }
  final files = (res.stdout as String)
      .split('\n')
      .map((s) => s.trim())
      .where((s) => s.isNotEmpty)
      .toList();

  final bad = <String>[];
  final bom = <String>[];
  var checked = 0;

  for (final rel in files) {
    if (_skipExt.any((e) => rel.toLowerCase().endsWith(e))) continue;
    final f = File('$root/$rel');
    if (!f.existsSync()) continue;
    checked++;
    final bytes = f.readAsBytesSync();
    if (bytes.length >= 3 &&
        bytes[0] == 0xEF &&
        bytes[1] == 0xBB &&
        bytes[2] == 0xBF) {
      bom.add(rel);
    }
    try {
      utf8.decode(bytes, allowMalformed: false);
    } catch (_) {
      bad.add(rel);
    }
  }

  stdout.writeln('檢查 $checked 個檔案（root: $root）');
  if (bad.isEmpty) {
    stdout.writeln('✓ 全部是合法 UTF-8');
  } else {
    stdout.writeln('✗ 以下檔案不是合法 UTF-8（會讓 flutter build 崩潰）：');
    for (final p in bad) {
      stdout.writeln('   $p');
    }
  }
  if (bom.isNotEmpty) {
    stdout.writeln('! 以下檔案有 UTF-8 BOM（建議移除，但不影響 flutter）：');
    for (final p in bom) {
      stdout.writeln('   $p');
    }
  }
  exit(bad.isEmpty ? 0 : 1);
}
