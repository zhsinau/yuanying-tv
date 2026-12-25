import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flauncher/widgets/dialog_focus.dart';
import 'package:flauncher/widgets/tv_tile.dart';

void main() {
  Future<String?> pressOk(WidgetTester tester, Widget Function(BuildContext) dialog) async {
    String? picked;
    await tester.pumpWidget(MaterialApp(navigatorObservers: [DialogFocus()],
        home: Builder(builder: (context) => TextButton(autofocus: true,
            onPressed: () async => picked = await showDialog<String>(context: context, builder: dialog),
            child: const Text('open')))));
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    return picked;
  }

  testWidgets('OK twice takes the first item of a menu', (tester) async {
    expect(await pressOk(tester, (context) => SimpleDialog(title: const Text('menu'), children: [
      for (final v in ['play', 'other'])
        SimpleDialogOption(onPressed: () => Navigator.pop(context, v), child: Text(v)),
    ])), 'play');
  });
  testWidgets('a menu opened by holding OK waits for a new press', (tester) async {
    String? picked;
    await tester.pumpWidget(MaterialApp(navigatorObservers: [DialogFocus()], shortcuts: okShortcuts,
        home: Builder(builder: (context) => TvTile(autofocus: true, onPressed: () => picked = 'tile',
            onLongPress: () async => picked = await showDialog<String>(context: context,
                builder: (context) => SimpleDialog(children: [
                  SimpleDialogOption(onPressed: () => Navigator.pop(context, 'play'), child: const Text('play')),
                ])),
            child: const Text('tile')))));
    await tester.pump();
    await tester.sendKeyDownEvent(LogicalKeyboardKey.select);
    await tester.pump(const Duration(milliseconds: 600));
    await tester.pumpAndSettle();
    for (var i = 0; i < 5; i++) {
      await tester.sendKeyRepeatEvent(LogicalKeyboardKey.select);
      await tester.pump(const Duration(milliseconds: 50));
    }
    await tester.sendKeyUpEvent(LogicalKeyboardKey.select);
    await tester.pumpAndSettle();
    expect(picked, isNull);
    expect(find.text('play'), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.select);
    await tester.pumpAndSettle();
    expect(picked, 'play');
  });
  testWidgets('a dialog that selects an item itself keeps it', (tester) async {
    expect(await pressOk(tester, (context) => AlertDialog(actions: [
      TextButton(onPressed: () => Navigator.pop(context, 'first'), child: const Text('first')),
      TextButton(autofocus: true, onPressed: () => Navigator.pop(context, 'second'), child: const Text('second')),
    ])), 'second');
  });
}
