import 'dart:async';
import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:flauncher/models/content_item.dart';
import 'package:flauncher/playback/candidate_display_policy.dart';
import 'package:flauncher/playback/candidate_qualification.dart';
import 'package:flauncher/playback/context_qualification.dart';
import 'package:flauncher/playback/episode_binding.dart';
import 'package:flauncher/playback/episodic_parser.dart';
import 'package:flauncher/playback/resource.dart';
import 'package:flauncher/playback/local_range_proxy.dart';
import 'package:flauncher/playback/pansou.dart';
import 'package:flauncher/playback/quark_resolver.dart';
import 'package:flauncher/playback/media_readiness.dart';
import 'package:flauncher/playback/serial_playback.dart';
import 'package:fake_async/fake_async.dart';
import 'package:flauncher/playback/movie_session.dart';
import 'recall_session_test.dart'
    show m, TestSources, TestQuark, TestBytes, MemoryStorage;
import 'package:flauncher/playback/serial_content_controller.dart';
import 'package:flauncher/widgets/launcher_search_keyboard.dart';
import 'package:flauncher/widgets/serial_content_page.dart';
import 'package:flauncher/widgets/web_search_page.dart';
import 'package:flauncher/widgets/tv_tile.dart';

const show = ContentItem(
    id: 'tv-test', title: '测试剧集', isTv: true, overview: '', date: '2026');
const movie = ContentItem(
    id: 'movie-test',
    title: '测试电影',
    originalTitle: 'Example Film',
    isTv: false,
    overview: '',
    date: '2026',
    providerIds: {'imdb': 'tt1234567'});
const share =
    ShareCandidate(shareId: 'serial', name: '测试剧集 2026', source: 'fixture');
ShareFile file(String name,
        {String? path,
        String? id,
        int size = 3000000000,
        double duration = 2700,
        bool directory = false}) =>
    ShareFile(
        share: share,
        id: id ?? name,
        parentId: 'season',
        name: name,
        path: path ?? '/测试剧集/Season 1/$name',
        size: size,
        duration: duration,
        directory: directory);
EpisodeSourceBinding binding(
        {String fid = 'season',
        bool confirmed = false,
        bool active = false,
        String kind = 'tv',
        List<ShareFile> files = const []}) =>
    EpisodeSourceBinding(
        contentKey: show.key,
        kind: kind,
        share: share,
        directoryFid: fid,
        directoryPath: '/测试剧集/Season 1',
        confirmed: confirmed,
        active: active,
        snapshot: files.map((f) => EpisodeSnapshotFile(f)).toList(),
        lastRefresh: DateTime(2026, 10, 7));

class SerialAccessFixture extends QuarkShareResolver {
  List<ShareFile> files = [];
  bool complete = true, authFail = false;
  int signs = 0;
  @override
  Future<SerialDirectoryListing> listSerialDirectory(
      ShareCandidate share, String fid, String path, Cancellation token,
      {int maxPages = 4}) async {
    token.check();
    return SerialDirectoryListing(files, complete: complete);
  }

  @override
  Future<ResolvedMedia> resolveShare(ShareFile file, Cancellation token) async {
    token.check();
    signs++;
    if (authFail) throw const PlaybackFailure('AUTH_REQUIRED');
    return ResolvedMedia(
        file: file,
        upstream: Uri.https('example.invalid', '/$signs'),
        headers: {},
        refresh: (_) => throw StateError('unused'));
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await ContextQualifier.load();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
        QuarkShareResolver.platform, (call) async {
      if(call.method=='readQuarkCookies') return ['__pus=fixture-account; Path=/'];
      throw StateError('Unexpected account fixture method: ${call.method}');
    });
  });
  tearDown(() => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
      .setMockMethodCallHandler(QuarkShareResolver.platform,null));
  test('explicit season markers, cross format and season conflicts', () {
    for (final n in [
      'S01E13.mp4',
      'S1E13.mp4',
      's01e13.mkv',
      'S01.E13.ts',
      'S01_E13.mp4',
      '1x13.mp4'
    ]) {
      final p = EpisodicParser.parse(file(n));
      expect(p.episodes, [13], reason: n);
      expect(p.season, 1);
      expect(p.confidence, EpisodeConfidence.high);
    }
    expect(EpisodicParser.parse(file('S02E13.mp4')).structured, false);
    expect(
        EpisodicParser.parse(
                file('S01E01.S02E02.mp4', path: '/show/S01E01.S02E02.mp4'))
            .structured,
        false);
  });
  test('explicit EP, Chinese numbering and raw bare-number fallback', () {
    for (final n in [
      'EP13.mp4',
      'Ep13.mkv',
      'E13.mp4',
      'Episode 13.mp4',
      '第13集.mp4',
      '第十三集.mp4'
    ]) expect(EpisodicParser.parse(file(n)).episodes, [13], reason: n);
    expect(EpisodicParser.parse(file('101.mp4')).structured, false);
    expect(
        EpisodicParser.parse(file('01.mp4'),
                showConfirmed: true,
                siblings: [file('01.mp4'), file('02.mp4'), file('03.mp4')])
            .confidence,
        EpisodeConfidence.medium);
    expect(
        EpisodicParser.parse(file('01.mp4', path: '/unknown/01.mp4'),
                showConfirmed: true,
                siblings: [file('01.mp4'), file('02.mp4'), file('03.mp4')])
            .structured,
        false);
    for (final n in [
      '12.5.mp4',
      '00001.mkv',
      'movie.2026.1080p.mp4',
      'S01E13.srt',
      'trailer.S01E13.mp4',
      'sample.S01E13.mp4'
    ]) expect(EpisodicParser.parse(file(n)).structured, false, reason: n);
  });
  test('multi-episode files retain exact coverage and specials stay local', () {
    expect(EpisodicParser.parse(file('S01E01-E02.mp4')).episodes, [1, 2]);
    expect(EpisodicParser.parse(file('S01E01E03.mp4')).episodes, [1, 3]);
    expect(EpisodicParser.parse(file('S01E01E03.mp4')).label, contains('1、3'));
    expect(EpisodicParser.parse(file('S01E03-E01.mp4')).structured, false);
    expect(EpisodicParser.parse(file('S01E01-03.mp4')).structured, false);
    expect(EpisodicParser.parse(file('EP01-EP03.mp4')).structured, false);
    expect(
        EpisodicParser.parse(file('S00E01.mp4', path: '/special/S00E01.mp4'))
            .season,
        0);
    expect(EpisodicParser.parse(file('OVA01.mp4')).scheme, 'special');
  });
  test(
      'variety validates date, issue, part and variant without fake episode ids',
      () {
    for (final n in [
      '20261007 上.mp4',
      '2026-10-07 上.mp4',
      '2026.10.07（上）.mp4'
    ]) {
      final p = EpisodicParser.parse(file(n), kind: 'variety');
      expect(p.date, '2026-10-07');
      expect(p.part, '上');
      expect(p.episodes, isEmpty);
    }
    expect(
        EpisodicParser.parse(file('2026-02-30.mp4'), kind: 'variety')
            .structured,
        false);
    expect(EpisodicParser.parse(file('20261007.mp4')).structured, false);
    expect(EpisodicParser.parse(file('第20261007期 下.mp4'), kind: 'variety').date,
        '2026-10-07');
    final p = EpisodicParser.parse(file('第13期 加更.mp4'), kind: 'variety');
    expect(p.issue, '13');
    expect(p.variant, '加更');
    expect(EpisodicParser.parse(file('上新节目20261007.mp4'), kind: 'variety').part,
        isNull);
  });
  test('episode grouping separates resources, missing episodes and extras', () {
    final p = EpisodeProjection.fromBinding(binding(confirmed: true, files: [
      file('S01E01.1080p.mp4'),
      file('S01E01.2160p.mp4'),
      file('S01E03.mp4'),
      file('trailer.mp4'),
      file('notes.txt')
    ]));
    expect(p.units.length, 2);
    expect(p.units.first.resources.length, 2);
    expect(p.units.last.locator.episodes, [3]);
    expect(p.raw.length, 2);
    final v = EpisodeProjection.fromBinding(binding(kind: 'variety', files: [
      file('20261007 上.mp4'),
      file('20261007 中.mp4'),
      file('20261007 下.mp4'),
      file('先导A.mp4'),
      file('先导B.mp4')
    ]));
    expect(v.units.length, 5);
    expect(
        v.units.where((u) => u.locator.date != null).map((u) => u.locator.part),
        ['上', '中', '下']);
  });
  test(
      'three preferences persist independently and never affect fixed classifier',
      () async {
    final prefs = await SharedPreferences.getInstance();
    await CandidateDisplayPreferences.save(
        prefs, 'movie', CandidateDisplayPreset.wide);
    await CandidateDisplayPreferences.save(
        prefs, 'tv', CandidateDisplayPreset.strict);
    expect(CandidateDisplayPreferences.load(prefs, 'movie'),
        CandidateDisplayPreset.wide);
    expect(CandidateDisplayPreferences.load(prefs, 'tv'),
        CandidateDisplayPreset.strict);
    expect(CandidateDisplayPreferences.load(prefs, 'variety'),
        CandidateDisplayPreset.standard);
    final f = file('测试电影.2026.1080p.WEB-DL.mp4',
        path: '/测试电影/测试电影.2026.1080p.WEB-DL.mp4', duration: 7200);
    final q = ContextQualifier.qualify(movie, f, [f]);
    final before = jsonEncode([q.identity, q.confidence, q.tier, q.reasons]);
    for (final preset in CandidateDisplayPreset.values) {
      MovieCandidateDisplayPolicy.classify(movie, f, [f], q, preset);
      final unchanged = ContextQualifier.qualify(movie, f, [f]);
      expect(
          jsonEncode([
            unchanged.identity,
            unchanged.confidence,
            unchanged.tier,
            unchanged.reasons
          ]),
          before);
    }
    expect(
        MovieCandidateDisplayPolicy.classify(
            movie, f, [f], q, CandidateDisplayPreset.standard),
        CandidateQualification.classify(movie, f, [f], q));
  });
  test(
      'wide recovers acquired neutral metadata without source-only very-wide rule',
      () {
    const q =
        Qualification(70, 70, 'PROBABLE', 'UNKNOWN', 0, null, null, [], []);
    final f = file('测试电影.2026.mp4', path: '/测试电影/测试电影.2026.mp4', duration: 0);
    expect(
        MovieCandidateDisplayPolicy.classify(
            movie, f, [f], q, CandidateDisplayPreset.standard),
        CandidateDisposition.rejected);
    expect(
        MovieCandidateDisplayPolicy.classify(
            movie, f, [f], q, CandidateDisplayPreset.wide),
        CandidateDisposition.suspected);
    final random = file('Arbitrary.Other.2026.mp4',
        path: '/unknown/Arbitrary.Other.2026.mp4', duration: 0);
    expect(
        MovieCandidateDisplayPolicy.classify(
            movie,
            random,
            [random],
            const Qualification(
                0, 70, 'AMBIGUOUS', 'UNKNOWN', 0, null, null, [], []),
            CandidateDisplayPreset.wide),
        CandidateDisposition.rejected);
  });
  test('wide cannot bypass hard media, episode, year, id or release conflicts',
      () {
    const q = Qualification(80, 100, 'PROBABLE', 'HQ-B', 10, 1080, 10, [], []);
    for (final n in [
      '测试电影.2025.mp4',
      '测试电影.S01E01.mp4',
      '测试电影.HDTS.mp4',
      '测试电影.trailer.mp4',
      '测试电影.7z',
      '测试电影.tt7654321.mp4'
    ]) {
      final f = file(n, path: '/测试电影/$n', duration: 7200);
      expect(
          MovieCandidateDisplayPolicy.classify(
              movie, f, [f], q, CandidateDisplayPreset.wide),
          CandidateDisposition.rejected,
          reason: n);
    }
    expect(
        TvCandidateDisplayPolicy.admit(CandidateDisplayPreset.wide,
            titleEvidence: true, episodeEvidence: true, conflict: true),
        false);
    expect(
        VarietyCandidateDisplayPolicy.admit(CandidateDisplayPreset.wide,
            titleEvidence: true, issueEvidence: true, conflict: true),
        false);
  });
  test(
      'confirmed directory persists by stable identity with one active and backups',
      () async {
    final prefs = await SharedPreferences.getInstance(),
        store = EpisodeBindingStore(prefs, profile: 'family');
    final a = binding(files: [file('S01E13.mp4')]), b = binding(fid: 'backup');
    final rows = [a, b];
    store.confirm(rows, a, user: true);
    store.confirm(rows, b, user: false, activate: false);
    await store.save(show.key, rows);
    final saved = store.load(show.key);
    expect(saved.length, 2);
    expect(saved.first.active, true);
    expect(saved.first.userConfirmed, true);
    expect(saved.last.confirmed, true);
    expect(saved.last.active, false);
    final text = prefs.getString(store.key(show.key))!;
    expect(text, contains('season'));
    expect(text, isNot(contains('download_url')));
    expect(text, isNot(contains('Cookie')));
    expect(
        EpisodeBindingStore(prefs, profile: 'other').load(show.key), isEmpty);
  });
  test(
      'refresh appends episodes, preserves removals, and partial listings do not invent loss',
      () {
    final b = binding(confirmed: true, files: [file('S01E13.mp4')]);
    b.refresh(SerialDirectoryListing([file('S01E13.mp4'), file('S01E14.mp4')]));
    expect(EpisodeProjection.fromBinding(b).units.length, 2);
    b.refresh(SerialDirectoryListing([file('S01E14.mp4')]));
    expect(b.snapshot.first.available, true);
    expect(b.snapshot.last.available, false);
    b.refresh(SerialDirectoryListing([], complete: false));
    expect(b.snapshot.first.available, true);
    expect(b.snapshot.last.available, false);
    b.refresh(SerialDirectoryListing([file('S01E13.mp4'), file('S01E14.mp4')]));
    expect(b.snapshot.every((r) => r.available), true);
  });
  test(
      'episode recognition does not bind an unknown show; user confirmation survives refresh',
      () async {
    final prefs = await SharedPreferences.getInstance(),
        store = EpisodeBindingStore(prefs);
    final unknown = EpisodeSourceBinding(
        contentKey: show.key,
        kind: 'tv',
        share: const ShareCandidate(shareId: 'unknown', name: 'unknown pack'),
        directoryFid: 's',
        directoryPath: '/Season 1');
    final c = SerialContentController(show, store,
        search: (_, __) async => [],
        read: (_, __, ___, ____) async =>
            SerialDirectoryListing([file('S01E13.mp4'), file('S01E14.mp4')]));
    c.bindings.add(unknown);
    await c.view(unknown);
    expect(unknown.confirmed, false);
    expect(c.candidates, [unknown]);
    await c.confirmCurrent();
    expect(unknown.userConfirmed, true);
    await c.refresh();
    expect(unknown.confirmed, true);
    expect(unknown.active, true);
    c.dispose();
  });
  test(
      'bounded refresh reads only active directory and stale response cannot replace selected directory',
      () async {
    final prefs = await SharedPreferences.getInstance(),
        store = EpisodeBindingStore(prefs);
    final a =
            binding(confirmed: true, active: true, files: [file('S01E13.mp4')]),
        b = binding(fid: 'backup', confirmed: true);
    await store.save(show.key, [a, b]);
    final pending = Completer<SerialDirectoryListing>();
    final reads = <String>[];
    final c = SerialContentController(show, store,
        search: (_, __) async => [],
        read: (_, fid, __, ___) {
          reads.add(fid);
          return fid == 'season'
              ? pending.future
              : Future.value(SerialDirectoryListing([file('S01E20.mp4')]));
        });
    final started = c.start();
    await Future<void>.delayed(Duration.zero);
    expect(c.current!.snapshot.single.file.name, 'S01E13.mp4');
    await c.view(c.bindings.last);
    pending.complete(SerialDirectoryListing([file('S01E99.mp4')]));
    await started;
    expect(reads, ['season', 'backup']);
    expect(c.current!.directoryFid, 'backup');
    expect(c.bindings.first.snapshot.single.file.name, 'S01E13.mp4');
    c.dispose();
  });
  test(
      'refresh errors preserve cached directory and disposal rejects late discovery',
      () async {
    final prefs = await SharedPreferences.getInstance(),
        store = EpisodeBindingStore(prefs);
    await store.save(show.key, [
      binding(confirmed: true, active: true, files: [file('S01E13.mp4')])
    ]);
    final pending = Completer<List<EpisodeSourceBinding>>();
    final c = SerialContentController(show, store,
        search: (_, __) => pending.future,
        read: (_, __, ___, ____) async => throw StateError('offline'));
    await c.start();
    expect(c.current!.snapshot.single.available, true);
    expect(c.error, isNotNull);
    final work = c.discover();
    c.dispose();
    pending.complete([binding(fid: 'late')]);
    await work;
    expect(store.load(show.key).length, 1);
  });
  testWidgets(
      'cached selector refresh adds E14 without moving E13 focus; raw view always remains',
      (tester) async {
    final prefs = await SharedPreferences.getInstance(),
        store = EpisodeBindingStore(prefs);
    await store.save(show.key, [
      binding(confirmed: true, active: true, files: [file('S01E13.mp4')])
    ]);
    final pending = Completer<SerialDirectoryListing>();
    ShareFile? played;
    final c = SerialContentController(show, store,
        search: (_, __) async => [],
        read: (_, __, ___, ____) => pending.future);
    await tester.pumpWidget(MaterialApp(
        home: SerialContentPage(
            content: show,
            controller: c,
            playFile: (f) async {
              played = f;
            })));
    await tester.pump();
    final key =
        'unit:serial:season:${EpisodeProjection.fromBinding(c.current!).units.single.key}';
    final tile = find.byKey(ValueKey(key));
    expect(tile, findsOneWidget);
    final tileFocus = tester.widget<TvTile>(tile).focusNode!;
    tileFocus.requestFocus();
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pump();
    expect(played!.name, 'S01E13.mp4');
    final focus = FocusManager.instance.primaryFocus;
    pending.complete(
        SerialDirectoryListing([file('S01E13.mp4'), file('S01E14.mp4')]));
    await tester.pumpAndSettle();
    expect(find.text('14'), findsOneWidget);
    expect(FocusManager.instance.primaryFocus, focus);
    await tester.tap(find.text('查看原始目录'));
    await tester.pumpAndSettle();
    expect(find.textContaining('S01E14.mp4'), findsWidgets);
    await tester.pumpWidget(const SizedBox());
    c.dispose();
  });
  testWidgets(
      'web search long D-pad traversal returns to search without focus loss; folder BACK is local',
      (tester) async {
    final prefs = await SharedPreferences.getInstance();
    var header = 0, dock = 0;
    final key = GlobalKey<WebSearchPageState>();
    await tester.pumpWidget(Provider.value(
        value: prefs,
        child: MaterialApp(
            home: Scaffold(
                body: WebSearchPage(
                    key: key,
                    focusHeader: () {
                      header++;
                    },
                    focusDock: () {
                      dock++;
                    },
                    showSettings: () {},
                    search: (_, __) async => List.generate(
                        80,
                        (i) =>
                            ShareCandidate(shareId: 's$i', name: 'result $i')),
                    listDirectory: (s, _, __) async => [
                          ShareFile(
                              share: s,
                              id: 'folder',
                              parentId: '0',
                              name: 'Season 1',
                              size: 0,
                              directory: true)
                        ])))));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('web-search-input')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('系统键盘'));
    await tester.pump();
    await tester.enterText(find.byType(TextField),'a');
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await tester.pumpAndSettle();
    expect(find.textContaining('result 0'), findsOneWidget);
    key.currentState!.focusContent();
    await tester.pumpAndSettle();
    for (var i = 0; i < 40; i++) {
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await tester.pump();
    }
    expect(find.textContaining('result 40'), findsOneWidget);
    expect(FocusManager.instance.primaryFocus, isNotNull);
    for (var i = 0; i < 40; i++) {
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
      await tester.pump();
    }
    expect(find.textContaining('result 0'), findsOneWidget);
    await tester.pumpAndSettle();
    expect(FocusManager.instance.primaryFocus?.context, isNotNull);
    final resultFocus = tester
        .widget<TvTile>(find
            .ancestor(of: find.textContaining('result 0'), matching: find.byType(TvTile))
            .first)
        .focusNode!;
    expect(resultFocus.hasPrimaryFocus, true);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(find.text('Season 1'), findsOneWidget);
    expect(key.currentState!.handleBack(), true);
    await tester.pumpAndSettle();
    expect(find.textContaining('result 0'), findsOneWidget);
    expect(key.currentState!.handleBack(), false);
    expect(header, 0);
    expect(dock, 0);
    await tester.pumpWidget(const SizedBox());
  });
  test(
      'display presets cannot mutate auto session selection, queue, state or provider/signing calls',
      () async {
    fakeAsync((clock) {
      final source = TestSources(), quark = TestQuark(), bytes = TestBytes();
      final session = MovieSession(
          'display-invariant', m, quark, source, bytes, MemoryStorage());
      session.start();
      clock.flushMicrotasks();
      clock.elapse(const Duration(seconds: 70));
      clock.flushMicrotasks();
      final before = [
        session.state,
        session.defaultResource,
        session.suspected.length,
        session.resources.length,
        source.calls,
        quark.inspected.length,
        bytes.calls,
        session.attemptGeneration
      ];
      for (final p in CandidateDisplayPreset.values)
        session.candidatesForDisplay(p);
      clock.flushMicrotasks();
      expect([
        session.state,
        session.defaultResource,
        session.suspected.length,
        session.resources.length,
        source.calls,
        quark.inspected.length,
        bytes.calls,
        session.attemptGeneration
      ], before);
      session.dispose();
      source.close();
      bytes.close();
    });
  });
  test(
      'manual serial playback requires fresh existence, auth, signing and strict media bytes',
      () async {
    final q = SerialAccessFixture(),
        bytes = TestBytes(),
        selected = file('S01E13.mp4');
    final preparation = SerialPlaybackPreparation(q, bytes);
    await expectLater(preparation.prepare(selected, Cancellation()),
        throwsA(isA<PlaybackFailure>()));
    expect(q.signs, 0);
    q.files = [file('S01E13.7z', id: selected.id)];
    await expectLater(preparation.prepare(selected, Cancellation()),
        throwsA(isA<PlaybackFailure>()));
    expect(q.signs, 0);
    q.files = [selected];
    q.authFail = true;
    await expectLater(preparation.prepare(selected, Cancellation()),
        throwsA(isA<PlaybackFailure>()));
    expect(bytes.calls, 0);
    q.authFail = false;
    bytes.fail = true;
    await expectLater(preparation.prepare(selected, Cancellation()),
        throwsA(isA<PlaybackFailure>()));
    bytes.fail = false;
    final first = await preparation.prepare(selected, Cancellation()),
        second = await preparation.prepare(selected, Cancellation());
    expect(first.upstream, isNot(second.upstream));
    expect(bytes.calls, 3);
    expect(first.file.id, selected.id);
    final t = Cancellation()..cancel();
    await expectLater(
        preparation.prepare(selected, t), throwsA(isA<PlaybackFailure>()));
    bytes.close();
  });
  test('partial revalidation is not mislabeled as a dead file', () async {
    final q = SerialAccessFixture()..complete = false, bytes = TestBytes();
    await expectLater(
        SerialPlaybackPreparation(q, bytes)
            .prepare(file('S01E13.mp4'), Cancellation()),
        throwsA(isA<PlaybackFailure>()
            .having((e) => e.kind, 'kind', 'DIRECTORY_PARTIAL')));
    expect(q.signs, 0);
    expect(bytes.calls, 0);
    bytes.close();
  });
  testWidgets('resource keyboard uses literal input when suggestions disabled',
      (tester) async {
    await tester.pumpWidget(
        const MaterialApp(home: ResourceSearchInput(suggestionEnabled: false)));
    await tester.tap(find.byKey(const ValueKey('search-key-0')));
    await tester.pump(const Duration(seconds: 1));
    expect(find.text('a'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });
}
