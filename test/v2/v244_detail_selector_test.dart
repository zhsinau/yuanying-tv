import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:flauncher/playback/episode_binding.dart';
import 'package:flauncher/playback/serial_content_controller.dart';
import 'package:flauncher/playback/quark_resolver.dart';
import 'package:flauncher/widgets/serial_content_page.dart';
import 'v244_episodic_test.dart' show show, binding, file;

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));
  for (final confirmed in [true, false]) {
    testWidgets('embedded selector confirmed=$confirmed and management return', (tester) async {
      final store = EpisodeBindingStore(await SharedPreferences.getInstance());
      await store.save(show.key, [binding(confirmed: confirmed, active: confirmed,
          files: [file('S01E13.mp4')])]);
      final c = SerialContentController(show, store,
          search: (_, __) async => [],
          read: (_, __, ___, ____) async => SerialDirectoryListing(
              [file('S01E13.mp4')], complete: true));
      c.current=c.bindings.single;
      await tester.pumpWidget(MaterialApp(home: Scaffold(body: SizedBox(
          height: 250, child: SerialContentPage(content: show, controller: c,
              embedded: true, detailPresentation:true, playFile: (_) async {})))));
      await tester.pumpAndSettle();
      expect(find.text('13'), confirmed ? findsOneWidget : findsNothing);
      expect(find.text('刷新当前目录'), findsNothing);
      expect(find.text('查看原始目录'), findsNothing);
      await tester.tap(find.text('查找资源'));
      await tester.pumpAndSettle();
      await c.view(c.bindings.single);
      await c.confirmCurrent();
      await tester.pumpAndSettle();
      expect(c.current!.userConfirmed, true);
      for(var n=0;n<3&&find.byType(SerialContentPage,skipOffstage:false).evaluate().length>1;n++){await tester.binding.handlePopRoute();await tester.pumpAndSettle();}
      expect(find.byType(SerialContentPage),findsOneWidget);
      expect(find.text('13'), findsOneWidget);
      expect(find.text('查找资源'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
      c.dispose();
    });
  }
}

