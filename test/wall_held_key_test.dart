import 'package:flauncher/models/content_item.dart';
import 'package:flauncher/widgets/content_grid.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('a held key adds one row per step and never makes the whole wall anew', (tester) async {
    tester.view.physicalSize = const Size(960, 540);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final items = [for (var i = 0; i < 360; i++)
      ContentItem(id: '$i', isTv: true, title: '第$i部', overview: '', date: '2026')];
    var made = 0;
    final grid = GlobalKey<ContentGridState>();
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: ContentGrid(
        key: grid, items: items, onOpen: (_) async {}, fullScreen: true,
        artwork: (_) { made++; return const SizedBox.expand(); }))));
    grid.currentState!.focusFirst();
    await tester.pumpAndSettle();
    int row() => int.parse(FocusManager.instance.primaryFocus!.debugLabel!.split(':').last.replaceAll(RegExp(r'\D'), '')) ~/ 6;
    expect(row(), 0);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.arrowDown);
    var most = 0;
    for (var i = 0; i < 40; i++) {
      // The screen now and then falls behind: three repeats before one frame.
      made = 0;
      for (var n = 0; n < (i % 5 == 0 ? 3 : 1); n++) await tester.sendKeyRepeatEvent(LogicalKeyboardKey.arrowDown);
      await tester.pump(const Duration(milliseconds: 50));
      if (made > most) most = made;
    }
    await tester.sendKeyUpEvent(LogicalKeyboardKey.arrowDown);
    await tester.pumpAndSettle();
    expect(most, lessThanOrEqualTo(6));
    expect(row(), greaterThanOrEqualTo(38));
    final rect = tester.getRect(find.text('第${row() * 6}部'));
    expect(rect.top, greaterThan(200));
    expect(rect.bottom, lessThan(540));
    // Separate presses all count, however fast.
    final before = row();
    for (var i = 0; i < 3; i++) await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pumpAndSettle();
    expect(row(), greaterThan(before));
  });
}
