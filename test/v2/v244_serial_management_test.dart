import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:flauncher/playback/episode_binding.dart';
import 'package:flauncher/playback/serial_content_controller.dart';
import 'package:flauncher/playback/quark_resolver.dart';
import 'package:flauncher/widgets/serial_content_page.dart';
import 'package:flauncher/widgets/tv_tile.dart';
import 'v244_episodic_test.dart' show show, binding, file;

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));
  testWidgets('management automatically searches once after entry without Enter', (tester) async {
    var calls = 0;
    final c = SerialContentController(show, EpisodeBindingStore(await SharedPreferences.getInstance()),
        search: (_, __) async { calls++; return []; },
        read: (_, __, ___, ____) async => SerialDirectoryListing([], complete: true));
    await tester.pumpWidget(MaterialApp(home: SerialContentPage(content: show,
        controller: c, startController: false, autoDiscover: true)));
    await tester.pumpAndSettle();
    expect(calls, 1);
    await tester.pump(const Duration(seconds: 2));
    expect(calls, 1);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox()); c.dispose();
  });
  testWidgets('folder Up reaches confirmation then Right reaches raw action', (tester) async {
    final store = EpisodeBindingStore(await SharedPreferences.getInstance());
    final folder = file('早-CHUN', directory: true);
    await store.save(show.key, [binding(files: [folder])]);
    final c = SerialContentController(show, store,
        search: (_, __) async => [],
        read: (_, __, ___, ____) async => SerialDirectoryListing([folder], complete: true));
    c.current = c.bindings.single;
    await tester.pumpWidget(MaterialApp(home: SerialContentPage(content: show,
        controller: c, startController: false)));
    await tester.pumpAndSettle();
    final tile = tester.widget<TvTile>(find.byKey(ValueKey('raw:${folder.identity.id}')));
    tile.focusNode!.requestFocus(); await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp); await tester.pump();
    final confirm = tester.widget<TvTile>(find.byKey(const ValueKey('serial-action:confirm')));
    expect(confirm.focusNode!.hasFocus, true);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight); await tester.pump();
    final raw = tester.widget<TvTile>(find.byKey(const ValueKey('serial-action:raw')));
    expect(raw.focusNode!.hasFocus, true);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter); await tester.pump();
    expect(c.raw, true);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox()); c.dispose();
  });
}
