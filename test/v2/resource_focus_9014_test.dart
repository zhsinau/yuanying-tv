import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:flauncher/playback/episode_binding.dart';
import 'package:flauncher/playback/serial_content_controller.dart';
import 'package:flauncher/playback/quark_resolver.dart';
import 'package:flauncher/widgets/serial_content_page.dart';
import 'package:flauncher/widgets/tv_tile.dart';
import 'v244_episodic_test.dart' as f;

void main() {
  for (final width in [1024.0, 1600.0]) {
    testWidgets('resource tabs traverse actual action rows and return from files $width', (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = Size(width, 1080);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final b = f.binding(files: [f.file('01.mkv', id: '1'), f.file('02.mkv', id: '2')]);
      final store = EpisodeBindingStore(prefs);
      await store.save(f.show.key, [b]);
      final c = SerialContentController(f.show, store, search: (_, __) async => [],
          read: (_, __, ___, ____) async => const SerialDirectoryListing([]));
      c.current = c.bindings.single;
      await tester.pumpWidget(MaterialApp(home: Scaffold(body: SerialContentPage(
          content: f.show, controller: c, startController: false, playFile: (_) async {}))));
      await tester.pumpAndSettle();
      TvTile tile(String key) => tester.widget<TvTile>(find.byKey(ValueKey('serial-action:$key')));
      final first = tile('tab-live').focusNode!;
      first.requestFocus(); await tester.pumpAndSettle();
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown); await tester.pumpAndSettle();
      final management = ['confirm', 'raw', 'transfer-selected', 'refresh', 'sources', 'batch'];
      expect(management.any((k) => tile(k).focusNode!.hasFocus), isTrue,
          reason: 'Down must reach an action below the tabs, not skip directly to a file');
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp); await tester.pumpAndSettle();
      expect(['tab-live', 'tab-history', 'tab-owned'].any((k) => tile(k).focusNode!.hasFocus), isTrue);
      tile('raw').focusNode!.requestFocus(); await tester.pumpAndSettle();
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight); await tester.pumpAndSettle();
      expect(tile('transfer-selected').focusNode!.hasFocus, isTrue);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft); await tester.pumpAndSettle();
      expect(tile('raw').focusNode!.hasFocus, isTrue);
      // Move through any wrapped action row before reaching the file grid.
      bool inFiles() => ['Serial unit:', 'Serial raw:'].any(
          (prefix) => FocusManager.instance.primaryFocus?.debugLabel?.startsWith(prefix) == true);
      for (var n = 0; n < 5 && !inFiles(); n++) {
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown); await tester.pumpAndSettle();
      }
      expect(inFiles(), isTrue);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp); await tester.pumpAndSettle();
      expect(management.any((k) => tile(k).focusNode!.hasFocus), isTrue);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox()); c.dispose();
    });
  }
}
