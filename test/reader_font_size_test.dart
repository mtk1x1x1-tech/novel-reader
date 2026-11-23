import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:novel_reader/services/settings.dart';

/// 回歸測試：
/// 1) 字級加減鍵按下後，同一個 build 影格內就要重畫（不能只存檔、重開 App 才生效）
/// 2) ReaderPage 必須訂閱 SettingsService（context.watch），不是 context.read
void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  testWidgets('setFontSize 後，監聽者立刻變大（不需重開 App）', (tester) async {
    final settings = SettingsService();
    final startSize = settings.fontSize.round();

    await tester.pumpWidget(
      ChangeNotifierProvider<SettingsService>.value(
        value: settings,
        child: MaterialApp(
          home: Scaffold(
            body: Consumer<SettingsService>(
              builder: (_, s, _) => Text(
                '測試',
                style: TextStyle(fontSize: s.fontSize),
              ),
            ),
          ),
        ),
      ),
    );

    expect(tester.widget<Text>(find.text('測試')).style!.fontSize,
        startSize);

    await settings.setFontSize(startSize + 1);
    await tester.pump();

    expect(tester.widget<Text>(find.text('測試')).style!.fontSize,
        startSize + 1,
        reason: 'setFontSize 後同一個影格內就要生效，不能等重開 App');
  });

  testWidgets('ReaderPage 有訂閱 SettingsService（不是 context.read）',
      (tester) async {
    final src =
        File('lib/ui/reader_page.dart').readAsStringSync(encoding: utf8);
    expect(src.contains('context.watch<SettingsService>()'), isTrue,
        reason: '建構時必須用 context.watch 監聽設定');
    expect(src.contains('context.read<SettingsService>()'), isFalse,
        reason: '建構時不可用 context.read，否則改字級不會重畫');
  });
}
