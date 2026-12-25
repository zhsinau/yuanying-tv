import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:flauncher/playback/context_qualification.dart';
import 'package:flauncher/playback/movie_session.dart';
import 'package:flauncher/playback/movie_watch_state.dart';
import 'package:flauncher/providers/personalization.dart';
import 'maintenance_p6_ui_test.dart' as baseline;

void main() {
  Future<(baseline.PreferencePlayback, Personalization, dynamic)> open(WidgetTester tester) async {
    await tester.runAsync(ContextQualifier.load);
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final watch = MovieWatchStateStore(prefs), people = Personalization(prefs);
    final service = baseline.PreferencePlayback(prefs, watch);
    final found = service.session.defaultResource!;
    service.session.defaultResource = null;
    service.session.resources.clear();
    service.session.loading = true;
    await baseline.mount(tester, service, people);
    return (service, people, found);
  }

  testWidgets('play pressed while still searching starts by itself once a source is ready', (tester) async {
    final (service, people, found) = await open(tester);
    await tester.tap(find.text('立即播放'));
    await tester.pump(const Duration(seconds: 1));
    expect(find.textContaining('找到后自动播放'), findsOneWidget);
    expect(service.played, isNull);
    service.session.defaultResource = found;
    service.session.resources.add(found);
    service.session.loading = false;
    service.session.notifyListeners();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 10));
    expect(service.played, 'B');
    await tester.pumpWidget(const SizedBox());
    service.dispose(); people.dispose(); service.watch.dispose();
  });

  testWidgets('nothing found: the wait ends with the search and says so', (tester) async {
    final (service, people, _) = await open(tester);
    await tester.tap(find.text('立即播放'));
    await tester.pump(const Duration(seconds: 1));
    service.session.loading = false;
    service.session.notifyListeners();
    await tester.pump();
    expect(find.textContaining('找到后自动播放'), findsNothing);
    expect(service.played, isNull);
    await tester.pumpWidget(const SizedBox());
    service.dispose(); people.dispose(); service.watch.dispose();
  });

  testWidgets('possible sources being checked: the button stays play, not a list', (tester) async {
    final (service, people, found) = await open(tester);
    final session = service.session;
    session.suspected.add(SuspectedMovieResource(found.file, const Qualification(75, 100, 'PROBABLE', 'HQ-A', 100, 2160, 26, ['HDR'], [])));
    session.notifyListeners();
    await tester.pump();
    expect(session.state, MovieResourceState.suspectedOnly);
    expect(find.text('查看资源'), findsNothing);
    await tester.tap(find.text('立即播放'));
    await tester.pump(const Duration(seconds: 1));
    session.loading = false;
    session.notifyListeners();
    await tester.pump();
    expect(find.text('查看资源'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
    service.dispose(); people.dispose(); service.watch.dispose();
  });

  testWidgets('no press, no playback; opening the list takes the wish back', (tester) async {
    final (service, people, found) = await open(tester);
    await tester.tap(find.text('立即播放'));
    await tester.pump();
    await tester.tap(find.text('更多资源'));
    await tester.pump(const Duration(milliseconds: 400));
    service.session.defaultResource = found;
    service.session.resources.add(found);
    service.session.loading = false;
    service.session.notifyListeners();
    await tester.pump(const Duration(seconds: 1));
    expect(service.played, isNull);
    await tester.pumpWidget(const SizedBox());
    service.dispose(); people.dispose(); service.watch.dispose();
  });
}
