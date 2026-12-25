import 'dart:async';

import 'package:flauncher/models/content_item.dart';
import 'package:flauncher/playback/dead_share_registry.dart';
import 'package:flauncher/playback/episode_binding.dart';
import 'package:flauncher/playback/movie_watch_state.dart';
import 'package:flauncher/playback/pansou.dart';
import 'package:flauncher/playback/quark_workspace.dart';
import 'package:flauncher/playback/resource.dart';
import 'package:flauncher/playback/search_provider.dart';
import 'package:flauncher/playback/smart_preparation_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'final_resolver_test.dart' as f;
import 'smart_prepare_integration_test.dart' as base;

const deadShare = ShareCandidate(shareId: 'gone-share', name: '嫁金钗 2026 4K 高码');
const liveShare = ShareCandidate(shareId: 'live-share', name: '嫁金钗 2026 4K DV 高码');
const slowShare = ShareCandidate(shareId: 'slow-share', name: '嫁金钗 2026 4K HDR');

SearchResource res(ShareCandidate s, String provider) => SearchResource(
    title: s.name,
    shareUrl: Uri.parse('https://pan.quark.cn/s/${s.shareId}'),
    providerId: provider);

class Fast implements SearchProvider {
  @override
  String get id => 'fast';
  @override
  Future<List<SearchResource>> search(SearchQuery q, {Cancellation? cancellation}) async =>
      [res(deadShare, id), res(liveShare, id)];
}

class Slow implements SearchProvider {
  final release = Completer<void>();
  @override
  String get id => 'slow';
  @override
  Future<List<SearchResource>> search(SearchQuery q, {Cancellation? cancellation}) async {
    await release.future;
    return [res(slowShare, id)];
  }
}

class Api extends base.Api {
  final reads = <String>[];
  @override
  Future<SerialDirectoryListing> listSerialDirectory(
      ShareCandidate s, String parent, String path, Cancellation t,
      {int maxPages = 4}) async {
    reads.add(s.shareId);
    if (s.shareId == deadShare.shareId) throw const PlaybackFailure('SHARE_NOT_FOUND');
    return SerialDirectoryListing([
      ShareFile(share: s, id: '${s.shareId}-e1', parentId: parent, name: 'S01E01.mkv',
          path: '$path/S01E01.mkv', size: 8000000000, videoWidth: 3840, duration: 2700),
    ]);
  }
}


const dvA = ShareCandidate(shareId: 'dv-a', name: '嫁金钗 2026 4K DV 高码');
const dvB = ShareCandidate(shareId: 'dv-b', name: '嫁金钗 2026 杜比视界 2160p');

class TwoDv implements SearchProvider {
  @override
  String get id => 'twodv';
  @override
  Future<List<SearchResource>> search(SearchQuery q, {Cancellation? cancellation}) async =>
      [res(dvA, id), res(dvB, id)];
}

class ThreeEpisodes extends base.Api {
  final reads = <String>[];
  @override
  Future<SerialDirectoryListing> listSerialDirectory(
      ShareCandidate s, String parent, String path, Cancellation t,
      {int maxPages = 4}) async {
    reads.add(s.shareId);
    return SerialDirectoryListing([
      for (var e = 1; e <= 3; e++)
        ShareFile(share: s, id: '${s.shareId}-e$e', parentId: parent,
            name: 'S01E0$e.DV.2160p.mkv', path: '$path/S01E0$e.DV.2160p.mkv',
            size: 8000000000, videoWidth: 3840, duration: 2700),
    ]);
  }
}

class Controller extends base.Controller {
  final List<SearchProvider> providers;
  Controller(super.preferences, super.watch, super.api, super.memory, this.providers);
  SearchProviderChain? _chain;
  @override
  SearchProviderChain get manualResourceSearch =>
      _chain ??= SearchProviderChain(providers, storage: memory,
          stagger: Duration.zero, searchTimeout: const Duration(seconds: 10));
}

/// 120 shares ahead of the live one: gone, or open but empty.
class Many implements SearchProvider {
  @override
  String get id => 'many';
  @override
  Future<List<SearchResource>> search(SearchQuery q, {Cancellation? cancellation}) async => [
        for (var i = 0; i < 120; i++)
          res(ShareCandidate(shareId: 'front-$i', name: '嫁金钗 2026 4K DV 高码'), id),
        res(liveShare, id),
      ];
}

class ManyApi extends Api {
  final bool gone;
  ManyApi({required this.gone});
  @override
  Future<SerialDirectoryListing> listSerialDirectory(
      ShareCandidate s, String parent, String path, Cancellation t,
      {int maxPages = 4}) async {
    if (!s.shareId.startsWith('front-')) {
      return super.listSerialDirectory(s, parent, path, t, maxPages: maxPages);
    }
    reads.add(s.shareId);
    if (gone) throw const PlaybackFailure('SHARE_NOT_FOUND');
    return SerialDirectoryListing([]);
  }
}

/// The full title finds only links that are gone; the plain name finds a live one.
class SeasonIndex implements SearchProvider {
  final asked = <String>[];
  @override
  String get id => 'season';
  @override
  Future<List<SearchResource>> search(SearchQuery q, {Cancellation? cancellation}) async {
    asked.add(q.keyword);
    return [
      if (q.keyword.contains('第二季'))
        for (var i = 0; i < 5; i++)
          res(ShareCandidate(shareId: 'front-$i', name: '嫁金钗 第二季 4K'), id)
      else
        res(const ShareCandidate(shareId: 'series', name: '嫁金钗 1-3季'), id),
    ];
  }
}

class SeasonApi extends Api {
  final bool gone;
  SeasonApi(this.gone);
  @override
  Future<SerialDirectoryListing> listSerialDirectory(
      ShareCandidate s, String parent, String path, Cancellation t,
      {int maxPages = 4}) async {
    reads.add(s.shareId);
    await Future<void>.delayed(const Duration(milliseconds: 5));
    if (gone && s.shareId.startsWith('front-')) throw const PlaybackFailure('SHARE_NOT_FOUND');
    return SerialDirectoryListing([
      ShareFile(share: s, id: '${s.shareId}-e1', parentId: parent, name: 'S02E01.mkv',
          path: '$path/S02E01.mkv', size: 8000000000, videoWidth: 3840, duration: 2700),
    ]);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('DeadShareRegistry', () {
    test('remembers, persists and expires dead shares', () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      var now = DateTime(2026, 12, 13);
      final r = DeadShareRegistry(prefs, now: () => now);
      expect(r.isDead('abc'), false);
      r.markDead('abc');
      await r.flush();
      expect(prefs.getString('search.deadShares.v1')!.contains('abc'), false,
          reason: 'only a hash is stored');
      final reloaded = DeadShareRegistry(prefs, now: () => now);
      expect(reloaded.isDead('abc'), true);
      now = now.add(const Duration(days: 8));
      expect(DeadShareRegistry(prefs, now: () => now).isDead('abc'), false);
    });

    test('stays bounded', () {
      final r = DeadShareRegistry(null);
      for (var i = 0; i < DeadShareRegistry.capacity + 10; i++) {
        r.markDead('s$i');
      }
      expect(r.size, DeadShareRegistry.capacity);
      expect(r.isDead('s0'), false);
      expect(r.isDead('s${DeadShareRegistry.capacity + 9}'), true);
    });
  });

  test('inspection starts before the slowest source answers; dead shares are skipped next time', () async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final api = Api(), memory = f.Memory(), slow = Slow();
    await memory.write('${QuarkWorkspace.registryKey}:fixture-account', {'rootFid': 'root', 'jobs': {}});
    final c = Controller(prefs, MovieWatchStateStore(prefs), api, memory, [Fast(), slow]);
    final smart = SmartPreparationService(c, base.work, EpisodeBindingStore(prefs));
    final owner = Object();
    smart.attachView(owner);

    final scan = smart.discover(owner: owner);
    for (var i = 0; i < 200 && !api.reads.contains(liveShare.shareId); i++) {
      await pumpEventQueue();
    }
    expect(api.reads, containsAll([deadShare.shareId, liveShare.shareId]),
        reason: 'fast source rows are read while the slow source is still pending');
    expect(api.reads.contains(slowShare.shareId), false);
    slow.release.complete();
    await scan;
    expect(api.reads.contains(slowShare.shareId), true);
    expect(c.deadShares.isDead(deadShare.shareId), true);
    expect(smart.choices.containsKey('1:1'), true);

    api.reads.clear();
    await smart.discover(owner: owner);
    expect(api.reads.contains(deadShare.shareId), false, reason: 'known dead share is not re-read');
    expect(api.reads.contains(liveShare.shareId), true);
    smart.detachView(owner);
    c.dispose();
  });

  for (final gone in [true, false]) {
    test(gone ? 'only dead links under the full title: the plain name is searched too'
        : 'live links under the full title: no second search', () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final api = SeasonApi(gone), memory = f.Memory(), index = SeasonIndex();
      await memory.write('${QuarkWorkspace.registryKey}:fixture-account', {'rootFid': 'root', 'jobs': {}});
      final c = Controller(prefs, MovieWatchStateStore(prefs), api, memory, [index]);
      final smart = SmartPreparationService(c,
          ContentItem(id: 'tmdb:tv:77', isTv: true, title: '嫁金钗  第二季', originalTitle: '', overview: '', date: '2026-01-01'),
          EpisodeBindingStore(prefs));
      final owner = Object();
      smart.attachView(owner);
      await smart.discover(owner: owner);
      expect(index.asked, ['嫁金钗 第二季', if (gone) '嫁金钗'], reason: 'and one space only');
      expect(api.reads.contains('series'), gone);
      expect(smart.choices.keys, ['2:1']);
      smart.detachView(owner);
      c.dispose();
    });
  }

  test('episode list opens once two DV shares agree; the slow source keeps going', () async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final api = ThreeEpisodes(), memory = f.Memory(), slow = Slow();
    await memory.write('${QuarkWorkspace.registryKey}:fixture-account', {'rootFid': 'root', 'jobs': {}});
    final c = Controller(prefs, MovieWatchStateStore(prefs), api, memory, [TwoDv(), slow]);
    final smart = SmartPreparationService(c, base.work, EpisodeBindingStore(prefs));
    final owner = Object();
    smart.attachView(owner);

    var returned = false;
    final scan = smart.discover(owner: owner).then((_) => returned = true);
    for (var i = 0; i < 400 && !returned; i++) {
      await pumpEventQueue();
    }
    expect(returned, true, reason: 'list released before the slow source answered');
    expect(smart.discovering, true, reason: 'search continues in the background');
    expect(smart.choices.keys.toSet(), {'1:1', '1:2', '1:3'});
    expect(smart.choices.values.every((ch) => ch.selected.dv), true);
    slow.release.complete();
    await scan;
    for (var i = 0; i < 400 && smart.discovering; i++) {
      await pumpEventQueue();
    }
    expect(smart.discovering, false);
    expect(api.reads.contains(slowShare.shareId), true);
    expect(smart.choices.keys.toSet(), {'1:1', '1:2', '1:3'});
    smart.detachView(owner);
    c.dispose();
  });

  for (final gone in [true, false]) {
    test(gone ? 'dead shares do not use up the directory limit'
        : 'the directory limit still holds for shares that open', () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final api = ManyApi(gone: gone), memory = f.Memory();
      await memory.write('${QuarkWorkspace.registryKey}:fixture-account', {'rootFid': 'root', 'jobs': {}});
      final c = Controller(prefs, MovieWatchStateStore(prefs), api, memory, [Many()]);
      final smart = SmartPreparationService(c, base.work, EpisodeBindingStore(prefs));
      final owner = Object();
      smart.attachView(owner);
      await smart.discover(owner: owner);
      expect(api.reads.length, gone ? 121 : 96);
      expect(smart.choices.containsKey('1:1'), gone);
      smart.detachView(owner);
      c.dispose();
    });
  }
}
