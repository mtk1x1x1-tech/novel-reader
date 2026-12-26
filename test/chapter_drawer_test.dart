import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:novel_reader/models/models.dart';
import 'package:novel_reader/ui/chapter_drawer.dart';

void main() {
  testWidgets('目錄抽屜：列出章節、標示目前章節、點擊回呼跳章', (tester) async {
    final chapters = [
      for (var i = 0; i < 5; i++)
        ChapterRef(key: 'k$i', url: 'u$i', title: '第${i + 1}章 標題', index: i),
    ];
    int? picked;
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        endDrawer: ChapterDrawer(
          chapters: chapters,
          currentIndex: 2,
          onPick: (i) => picked = i,
        ),
        body: Builder(
          builder: (c) => TextButton(
            onPressed: () => Scaffold.of(c).openEndDrawer(),
            child: const Text('open'),
          ),
        ),
      ),
    ));
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();

    expect(find.text('目錄'), findsOneWidget);
    expect(find.text('共 5 章・目前第 3 章'), findsOneWidget);
    expect(find.text('目前'), findsOneWidget);
    expect(find.text('第1章 標題'), findsOneWidget);
    expect(find.text('第5章 標題'), findsOneWidget);

    await tester.tap(find.text('第5章 標題'));
    await tester.pumpAndSettle();
    expect(picked, 4);
  });
}
