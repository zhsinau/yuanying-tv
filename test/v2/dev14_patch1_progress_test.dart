import 'package:flauncher/playback/episode_binding.dart';
import 'package:flauncher/playback/movie_watch_state.dart';
import 'package:flauncher/playback/smart_preparation_service.dart';
import 'package:flauncher/widgets/preparation_progress.dart';
import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'final_resolver_test.dart' as fixture;
import 'smart_prepare_integration_test.dart' as base;
import 'package:flauncher/playback/preparation_progress.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('discovery estimate reaches 95 after 180 seconds and never claims completion', () {
    for (final sample in {0: 0, 30: 15, 90: 47, 180: 95, 200: 95}.entries) {
      expect(
        PreparationProgress.discoveryEstimate(Duration(seconds: sample.key)),
        sample.value,
      );
    }
  });

  testWidgets('estimate keeps working after 180 seconds and ends when the catalogue is available', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final controller = base.Controller(prefs, MovieWatchStateStore(prefs), base.Api(), fixture.Memory());
    final owner = SmartPreparationService(controller, base.work, EpisodeBindingStore(prefs));
    var elapsed = Duration.zero;
    Widget view({bool available = false}) => MaterialApp(home: Scaffold(
      body: PreparationProgressView(owner, discovery: true, available: available,
          discoveryElapsed: () => elapsed),
    ));
    try {
      await tester.pumpWidget(view());
      expect(find.byType(LinearProgressIndicator), findsOneWidget);
      elapsed = const Duration(seconds: 200);
      await tester.pump(const Duration(seconds: 1));
      expect(find.text('探查仍在继续，请稍候 · 95%'), findsOneWidget);
      elapsed = const Duration(seconds: 90);
      await tester.pump(const Duration(seconds: 1));
      expect(find.text('探查仍在继续，请稍候 · 95%'), findsOneWidget);
      await tester.pumpWidget(view(available: true));
      expect(find.text('节目目录可用 · 100%（其余来源仍在探查）'), findsOneWidget);
      expect(find.byType(LinearProgressIndicator), findsNothing);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 1));
    } finally {
      owner.suspend();
      controller.dispose();
    }
  });
}