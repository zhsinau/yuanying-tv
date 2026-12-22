import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flauncher/playback/smart_preparation_service.dart';
import 'package:flauncher/playback/variety_catalogue.dart';
import 'package:flauncher/widgets/smart_start_dialog.dart';

void main() {
  test('variety names with overseas episode numbering are recognised', () {
    for (final (name, n) in [
      ('扯淡电影史.S01E03.1080p.mkv', 3),
      ('Cunk.on.Life.S01E01.mkv', 1),
      ('扯淡电影史 第5集.mp4', 5),
      ('07.mp4', 7),
      ('第2期上.mp4', 2),
    ]) {
      final e = VarietyEpisode.parse(name);
      expect(e.known, isTrue, reason: name);
      expect(e.order, n, reason: name);
    }
  });

  test('season folders and season-stripped titles', () {
    expect(SmartPreparationService.folderSeason('Season 3'), 3);
    expect(SmartPreparationService.folderSeason('The.Simpsons.S35.1080p.WEB'), 35);
    expect(SmartPreparationService.folderSeason('第三季'), 3);
    expect(SmartPreparationService.folderSeason('The.Simpsons.S35E01.mkv'), isNull);
    expect(SmartPreparationService.folderSeason('4K 高码'), isNull);
    expect(SmartPreparationService.stripSeason('骑有此理 第四季'), '骑有此理');
    expect(SmartPreparationService.stripSeason('Show Season 2'), 'Show');
    expect(SmartPreparationService.stripSeason('辛普森一家'), isNull);
  });

  testWidgets('picker shows one season at a time and offers missing seasons', (tester) async {
    String? result;
    await tester.pumpWidget(MaterialApp(home: Builder(builder: (context) => TextButton(
        onPressed: () async => result = await showSmartStartDialog(
            context, ['1:1', '1:2', '35:1', '35:2'], variety: false, totalSeasons: 36),
        child: const Text('open')))));
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    expect(find.text('第35季 第1集'), findsOneWidget);
    expect(find.text('第1季 第1集'), findsNothing);
    await tester.tap(find.text('第1季'));
    await tester.pumpAndSettle();
    expect(find.text('第1季 第1集'), findsOneWidget);
    expect(find.text('第35季 第1集'), findsNothing);
    await tester.tap(find.text('第36季（查找）'));
    await tester.pumpAndSettle();
    expect(result, 'season:36');
  });

  testWidgets('empty picker explains and focuses 继续探查资源', (tester) async {
    await tester.pumpWidget(MaterialApp(home: Builder(builder: (context) => TextButton(
        onPressed: () => showSmartStartDialog(context, const [], variety: false),
        child: const Text('open')))));
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    expect(find.textContaining('暂未找到可用资源'), findsOneWidget);
    final focused = FocusManager.instance.primaryFocus?.context?.widget;
    expect(find.ancestor(of: find.text('继续探查资源'), matching: find.byType(TextButton)), findsOneWidget);
    expect(focused, isNotNull);
  });
}
