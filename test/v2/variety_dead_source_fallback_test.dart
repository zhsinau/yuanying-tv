import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:flauncher/models/content_item.dart';
import 'package:flauncher/playback/episode_binding.dart';
import 'package:flauncher/playback/movie_watch_state.dart';
import 'package:flauncher/playback/network_health.dart';
import 'package:flauncher/playback/pansou.dart';
import 'package:flauncher/playback/quark_workspace.dart';
import 'package:flauncher/playback/resource.dart';
import 'package:flauncher/playback/search_provider.dart';
import 'package:flauncher/playback/serial_archive_attempts.dart';
import 'package:flauncher/playback/smart_preparation.dart';
import 'package:flauncher/playback/smart_preparation_service.dart';
import 'package:flauncher/providers/variety_youtube.dart';
import 'package:flauncher/widgets/variety_catalogue.dart';
import 'smart_prepare_integration_test.dart' as base;
import 'final_resolver_test.dart' as f;

const show = ContentItem(
    id: 'variety-dead-fixture', title: '心动的信号第九季', date: '2026',
    overview: '', isTv: true, kind: 'variety');

/// Three independent shares carry the same programme; some can be dead.
class Shares implements SearchProvider {
  final List<String> ids;
  Shares(this.ids);
  @override
  String get id => 'fixture';
  @override
  Future<List<SearchResource>> search(SearchQuery q, {Cancellation? cancellation}) async => [
        for (final share in ids)
          SearchResource(title: '心动的信号第九季 $share 4K',
              shareUrl: Uri.parse('https://pan.quark.cn/s/$share'), providerId: id)
      ];
}

class Api extends base.Api {
  final dead = <String>{};
  String deadKind = 'LINK_BAD';
  final accessed = <String>[];
  @override
  Future<SerialDirectoryListing> listSerialDirectory(
          ShareCandidate share, String parent, String path, Cancellation t,
          {int maxPages = 4}) async =>
      SerialDirectoryListing([
        ShareFile(share: share, id: 'episode1${share.shareId}', parentId: parent,
            name: '心动的信号第九季 第1期 4K.mkv', size: 6000000000, duration: 6000,
            path: '$path/心动的信号第九季 第1期 4K.mkv'),
        ShareFile(share: share, id: 'episode2${share.shareId}', parentId: parent,
            name: '心动的信号第九季 第2期 4K.mkv', size: 6000000000, duration: 6000,
            path: '$path/心动的信号第九季 第2期 4K.mkv'),
      ]);
  @override
  Future<Map<String, dynamic>> archiveShareAccess(ShareFile file, Cancellation t) async {
    accessed.add(file.share.shareId);
    if (dead.contains(file.share.shareId)) throw PlaybackFailure(deadKind);
    return super.archiveShareAccess(file, t);
  }
}

const series = ContentItem(
    id: 'series-gone-fixture', title: '嫁金钗', date: '2026', overview: '', isTv: true);

class SeriesShares extends Shares {
  SeriesShares(super.ids);
  @override
  Future<List<SearchResource>> search(SearchQuery q, {Cancellation? cancellation}) async => [
        for (final share in ids)
          SearchResource(title: '嫁金钗 2026 4K',
              shareUrl: Uri.parse('https://pan.quark.cn/s/$share'), providerId: id)
      ];
}

class SeriesApi extends Api {
  /// Each share holds another encode, not the same file.
  bool perShare = false;
  int _size(String share) => perShare ? 6000000000 + share.codeUnitAt(0) * 10000000 : 6000000000;
  @override
  int sizeOf(String source) => _size(source[source.length - 1]);
  @override
  Future<SerialDirectoryListing> listSerialDirectory(
          ShareCandidate share, String parent, String path, Cancellation t,
          {int maxPages = 4}) async =>
      SerialDirectoryListing([
        for (var i = 1; i <= 2; i++)
          ShareFile(share: share, id: 'episode$i${share.shareId}', parentId: parent,
              name: 'S01E0$i.mkv', size: _size(share.shareId), duration: 3000, path: '$path/S01E0$i.mkv'),
      ]);
}

Future<(SmartPreparationService, Api, String)> fixture(List<String> shares, Set<String> deadShares) async {
  SharedPreferences.setMockInitialValues({});
  final prefs = await SharedPreferences.getInstance(), memory = f.Memory(), api = Api();
  await memory.write('${QuarkWorkspace.registryKey}:fixture-account', {'rootFid': 'root', 'jobs': {}});
  final controller = base.Controller(prefs, MovieWatchStateStore(prefs), api, memory, source: Shares(shares));
  final smart = SmartPreparationService(controller, show, EpisodeBindingStore(prefs));
  smart.attachView(Object());
  await smart.discover();
  final slot = smart.choices.keys.firstWhere((k) => k.contains('"1"'));
  final choice = smart.choices[slot]!;
  // The selected (best-ranked) copy is the one that is dead.
  final selectedShare = smart.files[choice.selected.file]!.share.shareId;
  api.dead.addAll(deadShares.map((s) => s == 'selected' ? selectedShare : s));
  return (smart, api, slot);
}

class NoYoutube extends VarietyYouTube {
  @override
  Future<List<VarietyVideo>> cached(ContentItem _) async => [];
  @override
  Future<List<VarietyVideo>> discover(ContentItem _, {bool force = false}) async => [];
}

/// Catalogue-level fake: one already prepared programme whose owned file is gone.
class PreparedOwner extends SmartPreparationService {
  int recoveries = 0;
  bool recoverable = true;
  final String slot;
  PreparedOwner(super.service, super.target, super.store, this.slot) {
    final c = SmartCandidate(source: 'fixture', file: 'fixture', slot: slot,
        label: '心动的信号第九季 第1期.mkv', bytes: 6000000000, state: EvidenceState.verified);
    choices[slot] = SmartChoice(c, [], false, 'fixture');
    plan = SmartPreparationPlan(id: 'fixture', account: 'fixture-account', content: target.key, target: slot);
    plan!.inputs[slot] = 'fixture';
    selectedMedia[slot] = base.Api.row('owned-fixture', 'scope', '心动的信号第九季 第1期.mkv');
  }
  @override
  Future<void> restore() async {}
  @override
  Future<void> discoverIfDue(Object owner, {bool requirePlan = false}) async {}
  @override
  Future<void> discover({Object? owner, int? prepareEpisode, String? prepareSlot}) async {}
  @override
  Future<void> prepare({String? slot}) async => throw StateError('prepared media must not be re-prepared');
  @override
  Future<bool> recoverUnavailableVariety(String slot) async {
    recoveries++;
    if (!recoverable) error = '原夸克资源已失效，本期暂无其他可用备用来源；可长按查看资源或稍后重新探查';
    return recoverable;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('variety: a dead selected Quark copy falls back to the same programme backup', () async {
    final (smart, api, slot) = await fixture(['a', 'b', 'c'], {'selected'});
    final dead = smart.files[smart.choices[slot]!.selected.file]!.share.shareId;
    expect(smart.choices[slot]!.backups, isNotEmpty);
    await smart.prepare(slot: slot);
    expect(smart.selectedMedia.containsKey(slot), isTrue);
    final input = smart.plan!.inputs[slot]!;
    expect(smart.files[input]!.share.shareId, isNot(dead));
    expect(smart.files[input]!.name, contains('第1期'));
    expect(smart.plan!.fallbackUsed, contains(slot));
    // Exactly one successful cloud save; no other programme was prepared.
    expect(api.saves, 1);
    expect(smart.selectedMedia.keys, [slot]);
    expect(smart.plan!.inputs.keys, [slot]);
  });

  test('variety: an expired share (SHARE_NOT_FOUND) also falls back to a backup', () async {
    final (smart, api, slot) = await fixture(['a', 'b', 'c'], {'selected'});
    api.deadKind = 'SHARE_NOT_FOUND';
    final dead = smart.files[smart.choices[slot]!.selected.file]!.share.shareId;
    await smart.prepare(slot: slot);
    expect(smart.selectedMedia.containsKey(slot), isTrue);
    expect(smart.files[smart.plan!.inputs[slot]!]!.share.shareId, isNot(dead));
    expect(api.saves, 1);
  });

  test('variety: a home outage takes back the round and retries once the network is back', () async {
    NetworkHealth.shared.outageOverride = (_) async => true;
    addTearDown(() => NetworkHealth.shared.outageOverride = null);
    final (smart, api, slot) = await fixture(['a', 'b', 'c'], {'selected', 'a', 'b', 'c'});
    smart.attachView(Object());
    api.deadKind = 'NETWORK_TIMEOUT';
    await smart.prepare(slot: slot);
    expect(smart.selectedMedia.containsKey(slot), isFalse);
    expect(smart.plan!.attempts.values.where((n) => n > 0), isEmpty);
    expect(smart.plan!.fallbackUsed, isNot(contains(slot)));
    expect(smart.error, contains('网络断了'));
    api.dead.clear();
    NetworkHealth.shared.notifyRestored();
    for (var i = 0; i < 200 && !smart.selectedMedia.containsKey(slot); i++) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    expect(smart.selectedMedia.containsKey(slot), isTrue);
  });

  test('variety: a copy whose server does not answer while the network works moves on', () async {
    NetworkHealth.shared.outageOverride = (_) async => false;
    addTearDown(() => NetworkHealth.shared.outageOverride = null);
    final (smart, api, slot) = await fixture(['a', 'b', 'c'], {'selected'});
    api.deadKind = 'NETWORK_TIMEOUT';
    await smart.prepare(slot: slot);
    expect(smart.selectedMedia.containsKey(slot), isTrue);
    expect(smart.plan!.fallbackUsed, contains(slot));
  });

  test('variety: fallback is bounded and reports when every copy is dead', () async {
    final (smart, api, slot) = await fixture(['a', 'b', 'c', 'd', 'e'], {'a', 'b', 'c', 'd', 'e'});
    await smart.prepare(slot: slot);
    expect(smart.selectedMedia.containsKey(slot), isFalse);
    expect(api.saves, 0);
    // Original + varietyFallbackLimit copies + one after the fresh search, never the whole list.
    expect(api.accessed.length, 1 + SmartPreparationService.varietyFallbackLimit + 1);
    expect(smart.error, contains('重新搜索'));
    expect(api.accessed.toSet().length, api.accessed.length);
  });

  test('variety: when every known copy is dead, a fresh search finds a new copy', () async {
    final shares = ['a', 'b', 'c'];
    final (smart, api, slot) = await fixture(shares, {'a', 'b', 'c'});
    shares.add('z');
    await smart.prepare(slot: slot);
    expect(smart.selectedMedia.containsKey(slot), isTrue);
    expect(smart.files[smart.plan!.inputs[slot]!]!.share.shareId, 'z');
    expect(api.saves, 1);
    expect(smart.selectedMedia.keys, [slot]);
  });

  test('a save cut off by a power loss before its first request does not block the others', () async {
    final (smart, api, slot) = await fixture(['a', 'b'], {});
    final memory = smart.service.discoveryStorage;
    const other = 'serial-video-save:v1:fixture-account:another-show:file';
    const guard = 'serial-archive:guard:v2:fixture-account';
    await memory.write(other, {'account': 'fixture-account', 'sourceIdentity': 'file', 'movieKey': 'another-show',
        'attemptId': 'save-only', 'attemptJournalKey': other});
    await memory.write(guard, {'pausedBy': other, 'state': 'IN_FLIGHT', 'allowIndependent': false});
    await smart.prepare(slot: slot);
    expect(smart.selectedMedia.containsKey(slot), isTrue);
    expect(api.saves, 1);
    // One that may have been sent keeps its protection.
    await memory.write(other, {'account': 'fixture-account', 'attemptJournalKey': other, 'saveSubmitted': true});
    await memory.write(guard, {'pausedBy': other, 'state': 'IN_FLIGHT', 'allowIndependent': false});
    await expectLater(SerialArchiveAttempts.isolatePrevious(memory, 'fixture-account', 'x'), throwsA(isA<PlaybackFailure>()));
  });

  for (final kind in ['tv', 'variety']) {
    test('$kind: a saved file deleted from the drive is saved again from the same source', () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance(), memory = f.Memory(), api = kind == 'tv' ? SeriesApi() : Api();
      await memory.write('${QuarkWorkspace.registryKey}:fixture-account', {'rootFid': 'root', 'jobs': {}});
      final controller = base.Controller(prefs, MovieWatchStateStore(prefs), api, memory, source: kind == 'tv' ? SeriesShares(['a', 'b']) : Shares(['a', 'b']));
      final smart = SmartPreparationService(controller, kind == 'tv' ? series : show, EpisodeBindingStore(prefs));
      smart.attachView(Object());
      await smart.discover();
      final slot = smart.choices.keys.firstWhere((k) => kind == 'tv' ? k == '1:1' : k.contains('"1"'));
      await smart.prepare(slot: slot);
      final input = smart.plan!.inputs[slot], old = smart.selectedMedia[slot]!;
      expect(api.saves, 1);
      void deleteFolder(String fid) {
        for (final rows in api.owned.values) rows.removeWhere((r) => r.id == fid);
        api.owned.remove(fid);
      }
      deleteFolder(old.parentId);
      expect(await smart.recoverGone(slot), isTrue);
      expect(smart.plan!.inputs[slot], input);
      expect(smart.selectedMedia[slot]!.parentId, isNot(old.parentId));
      expect(api.saves, 2);
      // Its share is gone too: another copy.
      deleteFolder(smart.selectedMedia[slot]!.parentId);
      api.dead.add(smart.files[input]!.share.shareId);
      final moved = kind == 'tv' ? await smart.recoverGone(slot) : await smart.recoverUnavailableVariety(slot);
      expect(moved, isTrue);
      expect(smart.plan!.inputs[slot], isNot(input));
      expect(api.saves, 3);
      // The app was killed while saving again: what the file was made from is not on record.
      final now = smart.plan!.inputs[slot]!;
      deleteFolder(smart.selectedMedia[slot]!.parentId);
      smart.plan!.goneMedia.add(smart.selectedMedia[slot]!.identity.id);
      smart.plan!.inputs.remove(slot);
      smart.plan!.tasks.remove(slot);
      expect(kind == 'tv' ? await smart.recoverGone(slot) : await smart.recoverUnavailableVariety(slot), isTrue);
      expect(smart.plan!.inputs[slot], now);
      expect(api.saves, 4);
    });
  }

  test('tv: a saved file that does not play moves to another copy, never back to it', () async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance(), memory = f.Memory(), api = SeriesApi()..perShare = true;
    await memory.write('${QuarkWorkspace.registryKey}:fixture-account', {'rootFid': 'root', 'jobs': {}});
    final controller = base.Controller(prefs, MovieWatchStateStore(prefs), api, memory, source: SeriesShares(['a', 'b']));
    final smart = SmartPreparationService(controller, series, EpisodeBindingStore(prefs));
    smart.attachView(Object());
    await smart.discover();
    await smart.prepare(slot: '1:1');
    final input = smart.plan!.inputs['1:1'], old = smart.selectedMedia['1:1']!;
    expect(await smart.recoverGone('1:1', broken: true), isTrue);
    expect(smart.plan!.inputs['1:1'], isNot(input));
    expect(smart.selectedMedia['1:1']!.identity.id, isNot(old.identity.id));
    expect(api.saves, 2);
    // The damaged file is left to the usual cleanup, its record intact.
    final registry = await memory.read('${QuarkWorkspace.registryKey}:fixture-account');
    expect((registry!['jobs'] as Map).values.where((j) => j['journalKey'] == null), isEmpty);
    // The other one does not play either: nothing is left, and it says so.
    expect(await smart.recoverGone('1:1', broken: true), isFalse);
    expect(smart.error, contains('放不了'));
    expect(api.saves, 2);
    // Not on record any more after a kill: still no way back to what does not play.
    smart.plan!.inputs.remove('1:1');
    expect(await smart.recoverGone('1:1', broken: true), isFalse);
    expect(api.saves, 2);
  });

  test('variety: a prepared copy whose share is dead too moves to another copy', () async {
    final (smart, api, slot) = await fixture(['a', 'b'], {});
    await smart.prepare(slot: slot);
    final deadInput = smart.plan!.inputs[slot]!;
    final deadShare = smart.files[deadInput]!.share.shareId;
    expect(api.saves, 1);
    api.dead.add(deadShare);
    expect(await smart.recoverUnavailableVariety(slot), isTrue);
    expect(smart.plan!.inputs[slot], isNot(deadInput));
    expect(smart.files[smart.plan!.inputs[slot]!]!.name, contains('第1期'));
    expect(api.saves, 2);
    expect(smart.selectedMedia.keys, [slot]);
    // Nothing left to try: report false and keep the existing record untouched.
    final current = smart.plan!.inputs[slot];
    api.dead.add('a'); api.dead.add('b');
    expect(await smart.recoverUnavailableVariety(slot), isFalse);
    expect(smart.plan!.inputs[slot], current);
    expect(api.saves, 2);
  });

  test('variety: 5 minutes into a programme prepares only the next one', () async {
    final (smart, api, slot) = await fixture(['a', 'b'], {});
    await smart.prepare(slot: slot);
    expect(api.saves, 1);
    final next = smart.varietyNextSlot(slot)!;
    expect(next, contains('"2"'));
    final file = smart.selectedMedia[slot]!.identity.id;
    await smart.onWatch('s', smart.plan!.revision, 299999, file: file);
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(api.saves, 1);
    await smart.onWatch('s', smart.plan!.revision, 300000, file: file);
    for (var i = 0; i < 50 && !smart.selectedMedia.containsKey(next); i++) {
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
    expect(smart.selectedMedia.keys.toSet(), {slot, next});
    expect(api.saves, 2);
    // Watching longer never queues anything further.
    await smart.onWatch('s', smart.plan!.revision, 900000, file: file);
    await Future<void>.delayed(const Duration(milliseconds: 50));
    expect(api.saves, 2);
    expect(smart.varietyNextSlot(next), isNull);
  });

  test('follow-up: only when every prepared programme was watched and TMDB shows a new one', () async {
    final (smart, api, slot) = await fixture(['a', 'b'], {});
    await smart.prepare(slot: slot);
    smart.detachView(smart);
    expect(smart.followUpCandidate, isFalse, reason: 'page still open');
  });

  test('follow-up: TMDB air dates decide whether a variety show has something new', () async {
    final (smart, api, slot) = await fixture(['a', 'b'], {});
    final now = DateTime(2026, 11, 20);
    expect(smart.followUpAired(airLabels: const {}, now: now), isNull);
    expect(smart.followUpAired(airLabels: const {'2026-11-01': '第1期', '2026-11-08': '第2期'}, now: now), isFalse);
    expect(smart.followUpAired(airLabels: const {'2026-11-01': '第1期', '2026-11-15': '第3期'}, now: now), isTrue);
    // Not aired yet: not new.
    expect(smart.followUpAired(airLabels: const {'2026-11-01': '第1期', '2026-11-29': '第3期'}, now: now), isFalse);
  });

  // A second account (or device) on the same drive adopts the existing shared
  // root, so the switch prepares afresh there; it is not a dead source.
  test('variety: an account switch prepares afresh and does not move to backups', () async {
    final (smart, api, slot) = await fixture(['a', 'b'], {});
    final selected = smart.choices[slot]!.selected.file;
    api.account = 'other-account';
    await smart.prepare(slot: slot);
    expect(api.saves, 1);
    expect(smart.choices[slot]!.selected.file, selected);
    expect(smart.plan?.fallbackUsed ?? const <String>{}, isNot(contains(slot)));
  });

  testWidgets('catalogue: an ended programme opens the next one, then says why it stops', (tester) async {
    tester.view.physicalSize = const Size(1920, 1080);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final controller = base.Controller(prefs, MovieWatchStateStore(prefs), base.Api(), f.Memory());
    String key(int n) => VarietyVideo('BoD8E1LIgFM', '心动的信号第九季 第$n期', 'UC883KJNurPvauCdi_2DppXw', 6000).episode.key;
    final owner = PreparedOwner(controller, show, EpisodeBindingStore(prefs), key(1));
    owner.choices[key(2)] = owner.choices[key(1)]!;
    owner.selectedMedia[key(2)] = base.Api.row('owned-fixture-2', 'scope', '心动的信号第九季 第2期.mkv');
    final plays = <String>[];
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: VarietyCatalogue(owner: owner,
        youtubeFactory: () => NoYoutube(),
        play: (slot) async => plays.add(slot),
        nextAfter: (slot) async => slot == key(1) ? (key(2), '') : (null, '下一期还没有准备好'),
        details: (_) async {}, moreResources: () {}, library: () {}))));
    await tester.pumpAndSettle();
    await tester.tap(find.text('第1期'));
    await tester.pumpAndSettle();
    expect(plays, [key(1), key(2)]);
    expect(find.textContaining('下一期还没有准备好'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
    controller.dispose();
    controller.watch.dispose();
  });

  testWidgets('catalogue: the next programme is not ready yet: OK goes on with it, and the line says when it is', (tester) async {
    tester.view.physicalSize = const Size(1920, 1080);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final controller = base.Controller(prefs, MovieWatchStateStore(prefs), base.Api(), f.Memory());
    String key(int n) => VarietyVideo('BoD8E1LIgFM', '心动的信号第九季 第$n期', 'UC883KJNurPvauCdi_2DppXw', 6000).episode.key;
    final owner = PreparedOwner(controller, show, EpisodeBindingStore(prefs), key(1));
    owner.choices[key(2)] = SmartChoice(SmartCandidate(source: 'fixture', file: 'fixture-2', slot: key(2),
        label: '心动的信号第九季 第2期.mkv', bytes: 6000000000, state: EvidenceState.verified), [], false, 'fixture');
    owner.plan!.inputs[key(2)] = 'fixture-2';
    expect(owner.varietyNextSlot(key(1)), key(2));
    final plays = <String>[];
    late StateSetter refresh;
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: StatefulBuilder(builder: (context, set) {
      refresh = set;
      return VarietyCatalogue(owner: owner,
          youtubeFactory: () => NoYoutube(),
          play: (slot) async => plays.add(slot),
          nextAfter: (slot) async => (null, slot == key(1) ? '下一期还没有准备好：第2期' : ''),
          details: (_) async {}, moreResources: () {}, library: () {});
    }))));
    await tester.pumpAndSettle();
    await tester.tap(find.text('第1期'));
    await tester.pumpAndSettle();
    expect(plays, [key(1)]);
    expect(find.textContaining('下一期还没有准备好'), findsOneWidget);
    owner.selectedMedia[key(2)] = base.Api.row('owned-fixture-2', 'scope', '心动的信号第九季 第2期.mkv');
    refresh(() {});
    await tester.pumpAndSettle();
    expect(find.text('下一期已准备好，按确定播放'), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(plays, [key(1), key(2)]);
    await tester.pumpWidget(const SizedBox());
    controller.dispose();
    controller.watch.dispose();
  });

  testWidgets('catalogue: after the next programme played, the first arrow key moves on from it', (tester) async {
    tester.view.physicalSize = const Size(1920, 1080);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final controller = base.Controller(prefs, MovieWatchStateStore(prefs), base.Api(), f.Memory());
    String key(int n) => VarietyVideo('BoD8E1LIgFM', '心动的信号第九季 第$n期', 'UC883KJNurPvauCdi_2DppXw', 6000).episode.key;
    final owner = PreparedOwner(controller, show, EpisodeBindingStore(prefs), key(1));
    for (final n in [2, 3]) {
      owner.choices[key(n)] = SmartChoice(SmartCandidate(source: 'fixture', file: 'fixture-$n', slot: key(n),
          label: '心动的信号第九季 第$n期.mkv', bytes: 6000000000, state: EvidenceState.verified), [], false, 'fixture');
      owner.plan!.inputs[key(n)] = 'fixture-$n';
      owner.selectedMedia[key(n)] = base.Api.row('owned-fixture-$n', 'scope', '心动的信号第九季 第$n期.mkv');
    }
    // The page opens on 第2期; the viewer goes back to 第1期 and plays it.
    owner.plan!.target = key(2);
    var ended = false;
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: VarietyCatalogue(owner: owner,
        youtubeFactory: () => NoYoutube(),
        play: (_) async {},
        nextAfter: (slot) async {
          if (ended) return (null, '');
          ended = true;
          return (key(2), '');
        },
        details: (_) async {}, moreResources: () {}, library: () {}))));
    await tester.pumpAndSettle();
    String at() => ['第1期', '第2期', '第3期'].firstWhere(
        (label) => find.descendant(of: find.byElementPredicate((e) => e == primaryFocus?.context),
            matching: find.text(label)).evaluate().isNotEmpty, orElse: () => 'none');
    Future<void> press(LogicalKeyboardKey k) async { await tester.sendKeyEvent(k); await tester.pumpAndSettle(); }
    expect(at(), '第2期');
    await press(LogicalKeyboardKey.arrowLeft);
    expect(at(), '第1期');
    await tester.tap(find.text('第1期'));
    await tester.pumpAndSettle();
    expect(at(), '第2期');
    await press(LogicalKeyboardKey.arrowRight);
    expect(at(), '第3期');
    await tester.pumpWidget(const SizedBox());
    controller.dispose();
    controller.watch.dispose();
  });

  for (final recoverable in [true, false]) {
    testWidgets('catalogue: deleted prepared file ${recoverable ? 'switches copy and plays' : 'is reported'}', (tester) async {
      tester.view.physicalSize = const Size(1920, 1080);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final controller = base.Controller(prefs, MovieWatchStateStore(prefs), base.Api(), f.Memory());
      final slot = const VarietyVideo('BoD8E1LIgFM', '心动的信号第九季 第1期', 'UC883KJNurPvauCdi_2DppXw', 6000).episode.key;
      final owner = PreparedOwner(controller, show, EpisodeBindingStore(prefs), slot)
        ..recoverable = recoverable;
      var plays = 0;
      await tester.pumpWidget(MaterialApp(home: Scaffold(body: VarietyCatalogue(owner: owner,
          youtubeFactory: () => NoYoutube(),
          play: (_) async { plays++; if (plays == 1) throw const PlaybackFailure('RESOURCE_GONE'); },
          details: (_) async {}, moreResources: () {}, library: () {}))));
      await tester.pumpAndSettle();
      await tester.tap(find.text('第1期'));
      await tester.pumpAndSettle();
      expect(owner.recoveries, 1);
      expect(plays, recoverable ? 2 : 1);
      if (!recoverable) expect(find.textContaining('本期暂无其他可用备用来源'), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
      controller.dispose();
      controller.watch.dispose();
    });
  }
}
