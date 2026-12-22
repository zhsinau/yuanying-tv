import 'dart:io';
import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:provider/provider.dart';
import 'package:flauncher/models/content_item.dart';
import 'package:flauncher/playback/movie_watch_state.dart';
import 'package:flauncher/playback/movie_session.dart';
import 'package:flauncher/playback/playback_controller.dart';
import 'package:flauncher/playback/resource.dart';
import 'package:flauncher/playback/local_range_proxy.dart';
import 'package:flauncher/playback/context_qualification.dart';
import 'package:flauncher/playback/serial_progress.dart';
import 'package:flauncher/providers/personalization.dart';
import 'package:flauncher/widgets/movie_playback_actions.dart';
import 'recall_session_test.dart'
    show TestQuark, TestSources, TestBytes, MemoryStorage;
import '../support/wait.dart';

ContentItem movie(Map<String, String> ids, {String name = 'same'}) =>
    ContentItem(
        id: 'fixture:${ids.values.join(":")}',
        isTv: false,
        title: name,
        overview: '',
        date: '2026',
        providerIds: ids);

class LampSession extends MovieSession {
  MovieResourceState visual = MovieResourceState.searching;
  VerifiedMovieResource? chosen;
  LampSession(ContentItem m)
      : super('fixture', m, TestQuark(), TestSources(), TestBytes(),
            MemoryStorage());
  @override
  MovieResourceState get state => visual;
  @override
  VerifiedMovieResource? get defaultResource => chosen;
  void update(MovieResourceState v, VerifiedMovieResource? f) {
    visual = v;
    chosen = f;
    notifyListeners();
  }
}

class LampPlayback extends PlaybackController {
  final LampSession fixture;
  String? actualFile;
  LampPlayback(super.preferences, super.watch, this.fixture);
  @override
  MovieSession openMovie(ContentItem item) => fixture;
  @override MovieSession openMovieIdle(ContentItem item)=>openMovie(item);
  @override
  void leaveMovie(MovieSession s) => s.dispose();
  @override
  Future<void> play(ShareFile file,
      {ContentItem? movie,
      String? profileId,
      ResolvedMedia? preparedMedia,
      SerialProgressContext? serialProgress}) async {
    actualFile = file.name;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => SharedPreferences.setMockInitialValues({'personalization.v1': '{"active":"dad","profiles":[{"id":"dad","name":"甲"}]}'}));
  test(
      'TMDB legacy key stays exact; native Douban gains distinct namespace and restart resume',
      () async {
    final p = await SharedPreferences.getInstance(),
        s = MovieWatchStateStore(p);
    final tm = movie({'tmdb': '7'}), db = movie({'douban': '7'});
    await s.record(
        profileId: 'dad',
        item: tm,
        positionMs: 600000,
        durationMs: 3600000,
        resourceId: 'a');
    final old = p.getString('movie-watch-v2')!;
    expect(old, contains('"tmdbId":"7"'));
    await s.record(
        profileId: 'dad',
        item: db,
        positionMs: 960000,
        durationMs: 8073301,
        resourceId: 'b');
    final restored = MovieWatchStateStore(p);
    expect(restored.getForMovie('dad', tm)!.resumeMs, 570000);
    expect(restored.getForMovie('dad', db)!.resumeMs, 930000);
    expect(restored.get('dad', 'douban:7')!.lastResourceId, 'b');
    expect(restored.getForMovie('mom', db), isNull);
  });
  test(
      'exact dual IDs reuse native progress then persist reliable association; unrelated names do not merge',
      () async {
    final p = await SharedPreferences.getInstance(),
        s = MovieWatchStateStore(p);
    final db = movie({'douban': '11'}),
        dual = movie({'douban': '11', 'tmdb': '22'}),
        tm = movie({'tmdb': '22'}),
        other = movie({'tmdb': '33'});
    await s.record(
        profileId: 'p',
        item: db,
        positionMs: 600000,
        durationMs: 3600000,
        resourceId: 'r');
    expect(s.getForMovie('p', dual)!.resumeMs, 570000);
    expect(s.getForMovie('p', tm), isNull);
    expect(s.getForMovie('p', other), isNull);
    await Future<void>.delayed(const Duration(milliseconds: 1));
    await s.record(
        profileId: 'p',
        item: dual,
        positionMs: 900000,
        durationMs: 3600000,
        resourceId: 'new');
    final restored = MovieWatchStateStore(p);
    expect(restored.getForMovie('p', db)!.resumeMs, 870000);
    expect(restored.getForMovie('p', tm)!.resumeMs, 870000);
    expect(restored.continuing('p'), hasLength(1));
    expect(restored.getForMovie('p', other), isNull);
    expect(p.getString('movie-watch-v2'), contains('"tmdbId":"douban:11"'));
  });
  test(
      'TMDB historical progress accessible from explicit dual identity without destructive migration',
      () async {
    final p = await SharedPreferences.getInstance(),
        s = MovieWatchStateStore(p);
    final tm = movie({'tmdb': '22'}),
        dual = movie({'douban': '11', 'tmdb': '22'});
    await s.record(
        profileId: 'p',
        item: tm,
        positionMs: 600000,
        durationMs: 3600000,
        resourceId: 'r');
    final old = p.getString('movie-watch-v2');
    expect(MovieWatchStateStore(p).getForMovie('p', dual)!.resumeMs, 570000);
    expect(p.getString('movie-watch-v2'), old);
  });
  test('five minute, 95 percent and watched rules unchanged for native movie',
      () async {
    final p = await SharedPreferences.getInstance(),
        s = MovieWatchStateStore(p),
        db = movie({'douban': '1'});
    await s.record(
        profileId: 'p',
        item: db,
        positionMs: 299999,
        durationMs: 3600000,
        resourceId: 'r');
    expect(s.getForMovie('p', db)!.resumeMs, 0);
    await s.record(
        profileId: 'p',
        item: db,
        positionMs: 300000,
        durationMs: 3600000,
        resourceId: 'r');
    expect(s.getForMovie('p', db)!.resumeMs, 270000);
    await s.record(
        profileId: 'p',
        item: db,
        positionMs: 3420000,
        durationMs: 3600000,
        resourceId: 'r');
    expect(s.getForMovie('p', db)!.watched, true);
    await s.record(
        profileId: 'p',
        item: db,
        positionMs: 900000,
        durationMs: 3600000,
        resourceId: 'r');
    expect(s.getForMovie('p', db)!.resumeMs, 0);
    await s.mark('p', db, false);
    expect(s.getForMovie('p', db)!.watched, false);
  });
  test('unknown identities and nonmovies do not invent movie mapping',
      () async {
    expect(MovieWatchStateStore.movieId(movie({})), isNull);
    expect(
        MovieWatchStateStore.movieId(const ContentItem(
            id: 'tv',
            isTv: true,
            title: 'same',
            overview: '',
            date: '',
            providerIds: {'douban': '1'})),
        isNull);
  });
  test(
      'real controller native movie intent return then restart passes minus 30 seconds',
      () async {
    final root = await Directory.systemTemp.createTemp('movie-8201-');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(
        const MethodChannel('plugins.flutter.io/path_provider'),
        (_) async => root.path);
    final p = await SharedPreferences.getInstance(),
        s = MovieWatchStateStore(p),
        db = movie({'douban': '11'});
    final positions = <int>[];
    messenger.setMockMethodCallHandler(PlaybackController.platform, (c) async {
      if (c.method == 'playVideo') {
        positions.add(c.arguments['position']);
        return {
          'uri': c.arguments['uri'],
          'position': 960000,
          'duration': 8073301
        };
      }
      return true;
    });
    final file =
        TestQuark().file(const ShareCandidate(shareId: 'a', name: 'x'));
    late ResolvedMedia media;
    media = ResolvedMedia(
        file: file,
        upstream: Uri.parse('http://127.0.0.1:1/unused'),
        headers: {},
        refresh: (_) async => media);
    final c = PlaybackController(p, s);
    try {
      await c.play(file, movie: db, profileId: 'p', preparedMedia: media);
      await c.play(file, movie: db, profileId: 'p', preparedMedia: media);
      expect(positions, [0, 930000]);
      await Future<void>.delayed(const Duration(milliseconds: 1200));
      final log = File('${root.path}/playback-diagnostic-v1/playback-0.jsonl');
      final rows=(await log.readAsLines()).map((l)=>jsonDecode(l) as Map).toList();
      final launches=rows.where((r)=>r['event']=='player_launch').toList();
      expect(launches.length,2);
      for(final launch in launches){
        final summary=rows.singleWhere((r)=>r['event']=='player_startup_summary' && r['session']==launch['session']);
        expect(summary['playerStateObservable'],false);
        expect(summary.containsKey('readyObserved'),false);
        expect(summary['reason'],'UNKNOWN');
        expect(rows.any((r)=>r['event']=='resource_release_complete' && r['session']==launch['session']),true);
      }

      expect(MovieWatchStateStore(p).getForMovie('p', db)!.resumeMs, 930000);
    } finally {
      c.dispose();
      await Future<void>.delayed(const Duration(milliseconds: 50));
      messenger.setMockMethodCallHandler(PlaybackController.platform, null);
      messenger.setMockMethodCallHandler(
          const MethodChannel('plugins.flutter.io/path_provider'), null);
      await deleteWhenReleased(root);
    }
  });
  testWidgets(
      'four lamps filename default source and fixed primary text bounds',
      (t) async {
    final p = await SharedPreferences.getInstance(),
        s = MovieWatchStateStore(p),
        people = Personalization(p),
        m = movie({'douban': '1'}),
        session = LampSession(movie({'douban': '1'}));
    final c = LampPlayback(p, s, session);
    final file =
        TestQuark().file(const ShareCandidate(shareId: 'a', name: 'x'));
    final media = ResolvedMedia(
        file: file,
        upstream: Uri.parse('http://127.0.0.1:1/unused'),
        headers: {},
        refresh: (_) async => throw StateError('unused'));
    final verified = VerifiedMovieResource(
        file,
        const Qualification(100, 100, 'CONFIRMED', 'HQ', 100, 2160, 26, [], []),
        media);
    await t.pumpWidget(MultiProvider(
        providers: [
          ChangeNotifierProvider.value(value: s),
          ChangeNotifierProvider.value(value: people),
          ChangeNotifierProvider<PlaybackController>.value(value: c)
        ],
        child: MaterialApp(
            home: Scaffold(
                body: SizedBox(
                    width: 500,
                    child: MoviePlaybackActions(
                        movie: m, detailPresentation: true))))));
    for (final v in [
      MovieResourceState.searching,
      MovieResourceState.noResource,
      MovieResourceState.playableSearching,
      MovieResourceState.ready
    ]) {
      session.update(
          v,
          [MovieResourceState.playableSearching, MovieResourceState.ready]
                  .contains(v)
              ? verified
              : null);
      await t.pump();
      await t.pump(const Duration(milliseconds: 300));
      final lamp = find.byKey(const ValueKey('movie-resource-lamp'));
      expect(lamp, findsOneWidget);
      final opacity = t.widget<Opacity>(lamp).opacity;
      expect(
          opacity,
          (v == MovieResourceState.searching ||
                  v == MovieResourceState.playableSearching)
              ? lessThan(1)
              : 1);
      final dot = t.widget<Container>(
          find.descendant(of: lamp, matching: find.byType(Container)));
      expect(
          (dot.decoration as BoxDecoration).color,
          v == MovieResourceState.noResource
              ? Colors.redAccent
              : v == MovieResourceState.searching
                  ? Colors.amber
                  : Colors.greenAccent);
      expect(find.byKey(const ValueKey('default-movie-filename')),
          verified == session.chosen ? findsOneWidget : findsNothing);
      expect(t.takeException(), isNull);
    }
    await t.tap(find.text('立即播放'));
    await t.pump();
    expect(c.actualFile, file.name);
    final primaryBefore = t.getRect(find.text('立即播放'));
    final other = ShareFile(
        share: file.share,
        id: 'different',
        parentId: file.parentId,
        name: 'Another.original.video.with.a.long.name.mkv',
        size: file.size);
    final otherMedia = ResolvedMedia(
        file: other,
        upstream: media.upstream,
        headers: {},
        refresh: (_) async => throw StateError('unused'));
    session.update(MovieResourceState.ready,
        VerifiedMovieResource(other, verified.qualification, otherMedia));
    await t.pump();
    final filename =
        t.widget<Text>(find.byKey(const ValueKey('default-movie-filename')));
    expect(filename.data, other.name);
    expect(filename.maxLines, 1);
    expect(filename.overflow, TextOverflow.ellipsis);
    expect(t.getRect(find.text('立即播放')), primaryBefore);
    await t.tap(find.text('立即播放'));
    await t.pump();
    expect(c.actualFile, other.name);

    await s.record(
        profileId: people.activeId,
        item: m,
        positionMs: 960000,
        durationMs: 8073301,
        resourceId: file.identity.id);
    await t.pump();
    expect(find.textContaining('继续观看'), findsOneWidget);
    await t.pumpWidget(const SizedBox());
    c.dispose();
    s.dispose();
    people.dispose();
  });
}
