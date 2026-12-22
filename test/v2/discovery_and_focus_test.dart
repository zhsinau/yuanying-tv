import 'dart:async';
import 'package:flauncher/playback/context_qualification.dart';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:flauncher/models/content_item.dart';
import 'package:flauncher/playback/pansou.dart';
import 'package:flauncher/playback/search_provider.dart';
import 'package:flauncher/playback/resource.dart';
import 'package:flauncher/playback/frozen_movie_sources.dart';
import 'package:flauncher/playback/recent_releases.dart';
import 'package:flauncher/playback/discovery_storage.dart';
import 'package:flauncher/playback/movie_watch_state.dart';
import 'package:flauncher/playback/playback_controller.dart';
import 'package:flauncher/playback/temporal_quality.dart';
import 'package:flauncher/playback/file_order.dart';
import 'package:flauncher/providers/personalization.dart';
import 'package:flauncher/providers/discovery_service.dart';
import 'package:flauncher/widgets/movie_playback_actions.dart';
import 'package:flauncher/providers/douban_feed.dart';
import '../support/wait.dart';

class PendingPanSou implements SearchProvider {
  final pending = Completer<List<SearchResource>>();
  int calls = 0;
  @override
  Future<List<SearchResource>> search(SearchQuery q,
      {Cancellation? cancellation}) {
    calls++;
    return pending.future;
  }

  @override
  String get id => 'pending';
}

class PendingMovieSources extends FrozenMovieSources {
  final PendingPanSou pending;
  PendingMovieSources(this.pending);
  @override Future<List<ShareCandidate>> search(MovieSourceSpec spec,ContentItem movie,Cancellation token,String sessionId) async {
    if(spec.id!='site1')return [];
    final results=await pending.search(SearchQuery(movie.title),cancellation:token);
    token.check();return results.map((v)=>v.candidate).toList();
  }
}
ContentItem film(String id, String date, {double rating = 8}) => ContentItem(
    id: 'douban:$id',
    originatingProvider: 'douban',
    isTv: false,
    title: 'Film $id',
    overview: '',
    date: date,
    providerIds: {'douban': id, 'tmdb': id},
    ratings: [ContentRating('Douban', rating)],popularity:{'chinaReleaseDate':date,'chinaReleaseEvidence':'douban:中国大陆:theatrical:earliest'});
void main() {
  test('foreground cancels background inspection, preserves evidence and resumes after all owners release', () async {
    final dir = await Directory.systemTemp.createTemp('ltv-priority-');
    final cache = RecentReleaseAvailabilityCache(
        ResourceDiscoveryStorage(directory: () async => dir),
        clock: () => DateTime(2026, 10, 5));
    final first = Completer<ShareFile?>();
    Cancellation? inspection;
    var calls = 0;
    final file = ShareFile(share: const ShareCandidate(shareId: 'a', name: 'a'),
        id: 'f', parentId: '0', name: 'Film', size: 30);
    try {
      await cache.mergeCandidates([ReleaseCandidate(film('1', '2026-09-01'), DateTime(2026, 9, 1))]);
      final work = cache.refresh((_, token) {
        inspection = token;
        return ++calls == 1 ? first.future : Future.value(file);
      });
      final releaseSearch = cache.beginForeground();
      final releasePlayback = cache.beginForeground();
      expect(inspection!.cancelled, true);
      first.complete(file); // A late positive result cannot populate the row.
      await Future<void>.delayed(Duration.zero);
      expect(cache.items, isEmpty);
      releaseSearch();
      releaseSearch(); // Idempotent ownership release.
      await Future<void>.delayed(Duration.zero);
      expect(calls, 1);
      releasePlayback();
      await work;
      expect(calls, 2);
      expect(cache.items.single.key, film('1', '2026-09-01').key);
    } finally {
      cache.dispose();
      await deleteWhenReleased(dir);
    }
  });
  test('current Douban pubdate supplies only explicit mainland theatrical dates', () {
    final base = {'id': 'new', 'title': 'Film', 'type': 'movie', 'year': '2026'};
    final movie = DoubanFeedApi.mapItem({...base, 'pubdate': ['2026-07-01(美国)', '2026-08-01(中国大陆)']});
    expect(movie.popularity['chinaReleaseDate'], '2026-08-01');
    expect(DoubanFeedApi.mapItem({...base, 'pubdate': ['2026-08-01(中国大陆网络)']}).popularity, isEmpty);
    expect(DoubanFeedApi.mapItem({...base, 'pubdate': ['2026-08-01(中国大陆)'], 'webisode': true}).popularity, isEmpty);
    expect(DoubanFeedApi.mapItem({...base, 'pubdates': ['2026-08-01(中国大陆)']}).popularity['chinaReleaseDate'], '2026-08-01');
  });
  test('time quotas refill only toward older buckets without lowering rating',
      () {
    final now = DateTime(2026, 10, 5), candidates = <ContentItem>[];
    for (final group in [
      ('2026-01-01', 2),
      ('2024-01-01', 8),
      ('2022-01-01', 8),
      ('2015-01-01', 8)
    ]) {
      for (var i = 0; i < group.$2; i++)
        candidates.add(film('${group.$1}-$i', group.$1));
    }
    candidates.add(film('bad', '2026-01-01', rating: 6.9));
    final selected = temporalQuality(candidates, now: now);
    expect(selected.length, 10);
    expect(selected.where((i) => i.year == '2026').length, 2);
    expect(selected.where((i) => i.year == '2024').length, 5);
    expect(selected.where((i) => i.year == '2022').length, 2);
    expect(selected.where((i) => i.year == '2015').length, 1);
    expect(selected.any((i) => i.rating < 7), false);
  });
  test(
      'availability persists across outage/restart, expiry cancels and late response cannot revive',
      () async {
    final dir = await Directory.systemTemp.createTemp('ltv-discovery-test-');
    final storage = ResourceDiscoveryStorage(directory: () async => dir);
    var now = DateTime(2026, 10, 5);
    final cache = RecentReleaseAvailabilityCache(storage, clock: () => now);
    final item = film('1', '2026-04-06');
    final file = ShareFile(
        share: const ShareCandidate(shareId: 'a', name: 'a'),
        id: 'f',
        parentId: '0',
        name: 'Film',
        size: 30);
    try {
      await cache
          .mergeCandidates([ReleaseCandidate(item, DateTime(2026, 4, 6))]);
      await cache.refresh((_, __) async => file);
      expect(cache.items.single.key, item.key);
      var calls = 0;
      await cache.refresh((_, __) async {
        calls++;
        throw const PlaybackFailure('NETWORK_FAILED');
      });
      expect(calls, 0);
      expect(cache.items.length, 1);
      final restarted =
          RecentReleaseAvailabilityCache(storage, clock: () => now);
      await restarted.load();
      expect(restarted.items.length, 1);
      restarted.dispose();
      final other = film('2', '2026-04-06');
      await cache
          .mergeCandidates([ReleaseCandidate(other, DateTime(2026, 4, 6))]);
      final pending = Completer<ShareFile?>();
      final refreshing = cache.refresh((_, __) => pending.future);
      await Future<void>.delayed(Duration.zero);
      now = DateTime(2026, 10, 7);
      await cache.expire();
      pending.complete(file);
      await refreshing;
      expect(cache.items, isEmpty);
    } finally {
      cache.dispose();
      await deleteWhenReleased(dir);
    }
  });
  test('uncertain check retries at most daily and never creates availability',
      () async {
    final dir = await Directory.systemTemp.createTemp('ltv-retry-test-');
    var now = DateTime(2026, 10, 5);
    final cache = RecentReleaseAvailabilityCache(
        ResourceDiscoveryStorage(directory: () async => dir),
        clock: () => now);
    var calls = 0;
    try {
      await cache.mergeCandidates(
          [ReleaseCandidate(film('2', '2026-09-01'), DateTime(2026, 9, 1))]);
      Future<ShareFile?> fail(ContentItem _, Cancellation __) async {
        calls++;
        throw const PlaybackFailure('VALIDITY_UNCERTAIN');
      }

      await cache.refresh(fail);
      await cache.refresh(fail);
      expect(calls, 1);
      expect(cache.items, isEmpty);
      now = now.add(const Duration(days: 1));
      await cache.refresh(fail);
      expect(calls, 2);
    } finally {
      cache.dispose();
      await deleteWhenReleased(dir);
    }
  });
  test('file sort handles mixed sequence spellings, dates and natural numbers',
      () {
    const share = ShareCandidate(shareId: 'a', name: 'a');
    ShareFile f(String name) =>
        ShareFile(share: share, id: name, parentId: '0', name: name, size: 10);
    final files = ['第六集.mkv', 'EP4.mkv', 'E05.mkv', '03.mkv', '2.mkv', '01.mkv']
        .map(f)
        .toList();
    expect(sortFiles(files, FileOrder.smart).map((f) => episodeNumber(f.name)),
        [1, 2, 3, 4, 5, 6]);
    expect(naturalCompare('part2', 'part10'), lessThan(0));
    expect(filenameDate('2026.02.13.mkv'), 20260213);
    expect(filenameDate('0220.mkv'), 20000220);
    expect(filenameDate('2026-13-42.mkv'), null);
  });
  testWidgets('D-pad focus moves while detail MovieSession awaits a source',
      (tester) async {
    await tester.runAsync(ContextQualifier.load);
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final watch = MovieWatchStateStore(prefs), pending = PendingPanSou();
    final controller =
        PlaybackController(prefs, watch, searchProvider: pending,movieSources:PendingMovieSources(pending));
    final people = Personalization(prefs);
    await tester.pumpWidget(MultiProvider(
        providers: [
          ChangeNotifierProvider.value(value: watch),
          ChangeNotifierProvider.value(value: controller),
          ChangeNotifierProvider.value(value: people),
          ChangeNotifierProvider(create: (_) => DiscoveryService()),
        ],
        child: MaterialApp(
            home: Scaffold(
                body: SizedBox(
                    width: 700,
                    child: MoviePlaybackActions(
                        movie: film('157336', '2014-11-12')))))));
    await tester.pump();
    await tester.tap(find.text('播放'));
    // Let the bounded cached-file head start elapse; focus must remain live
    // during both that phase and the subsequent actual provider request.
    await tester.pump(const Duration(milliseconds: 750));
    expect(pending.calls, 1);
    expect(find.text('正在寻找片源…'), findsOneWidget);
    final before = FocusManager.instance.primaryFocus;
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.pump();
    expect(FocusManager.instance.primaryFocus, isNot(same(before)));
    expect(pending.pending.isCompleted, false);
    pending.pending.complete([]);
    await tester.pump();
    await tester.pump();
    await tester.pumpWidget(const SizedBox());
    controller.dispose();
    watch.dispose();
    people.dispose();
  });
}
