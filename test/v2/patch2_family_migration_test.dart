import 'package:flauncher/models/content_item.dart';
import 'package:flauncher/playback/resource.dart';
import 'package:flauncher/playback/smart_preparation.dart';
import 'package:flauncher/playback/variety_catalogue.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:flauncher/playback/episode_binding.dart';
import 'package:flauncher/playback/movie_watch_state.dart';
import 'package:flauncher/playback/quark_workspace.dart';
import 'package:flauncher/playback/smart_preparation_service.dart';
import 'dev9_upgrade_integration_test.dart' as fixture;
import 'final_resolver_test.dart' as storage;
import 'smart_prepare_integration_test.dart' as base;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('same account second viewer reuses first viewer prepared media', () async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final memory = storage.Memory(), api = fixture.UpgradeApi();
    await memory.write('${QuarkWorkspace.registryKey}:fixture-account', {
      'rootFid': 'root', 'jobs': {},
    });
    final owner = fixture.Owner(prefs, MovieWatchStateStore(prefs), api, memory);
    final dad = SmartPreparationService(owner, base.work, EpisodeBindingStore(prefs, profile: 'dad'));
    final daughter = SmartPreparationService(owner, base.work, EpisodeBindingStore(prefs, profile: 'daughter'));
    try {
      await dad.prepare(slot: '1:26');
      await dad.batch?.completion;
      expect(dad.selectedMedia['1:26'], isNotNull);
      expect(api.saves, 1);
      await daughter.restore();
      expect(daughter.selectedMedia['1:26']?.identity.id,
          dad.selectedMedia['1:26']!.identity.id);
      expect(api.saves, 1);
    } finally {
      dad.suspend();
      daughter.suspend();
      await dad.batch?.completion;
      owner.dispose();
    }
  });

  for (final first in ['dad', 'daughter']) {
    test('concurrent household prepare and restart reuse the same file ($first)', () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final memory = storage.Memory(), api = fixture.UpgradeApi();
      await memory.write('${QuarkWorkspace.registryKey}:fixture-account', {
        'rootFid': 'root', 'jobs': {},
      });
      final watch = MovieWatchStateStore(prefs);
      final owner = fixture.Owner(prefs, watch, api, memory);
      final other = first == 'dad' ? 'daughter' : 'dad';
      SmartPreparationService viewer(String profile) =>
          SmartPreparationService(owner, base.work, EpisodeBindingStore(prefs, profile: profile));
      final a = viewer(first), b = viewer(other);
      try {
        await Future.wait([a.prepare(slot: '1:26'), b.prepare(slot: '1:26')]);
        await Future.wait([a.restore(), b.restore()]);
        final id = a.selectedMedia['1:26']!.identity.id;
        expect(b.selectedMedia['1:26']!.identity.id, id);
        expect(api.saves, 1);
        final restarted = viewer(other);
        final snapshots = Map.of(memory.data);
        await restarted.restore();
        await restarted.restore();
        expect(restarted.selectedMedia['1:26']!.identity.id, id);
        expect(memory.data, snapshots);
        expect(restarted.familyBinding?.snapshot.map((row) => row.file.identity.id).toSet().length, 1);
        api.account = 'another-account';
        await restarted.restore();
        expect(restarted.selectedMedia, isEmpty);
        expect(restarted.familyBinding, isNull);
        expect(api.saves, 1);
        restarted.suspend();
      } finally {
        a.suspend();
        b.suspend();
        owner.dispose();
      }
    });
  }

  test('season nine imports both qualified copies, ranks high and keeps personal pins and journals', () async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final memory = storage.Memory(), api = fixture.UpgradeApi();
    final watch = MovieWatchStateStore(prefs);
    final controller = fixture.Owner(prefs, watch, api, memory);
    const show = ContentItem(id: 'offline-signal-s9', title: '心动的信号 第九季',
        isTv: true, kind: 'variety', overview: '', date: '2026');
    final slot = VarietyEpisode.parse('第01期.mkv').key;
    Future<void> seed(String profile, {required bool high, required bool pin}) async {
      final share = ShareCandidate(shareId: profile, name: show.title);
      final label = high ? '第01期 4K DV.mkv' : '第01期 1080p SDR.mkv';
      final source = ShareFile(share: share, id: 'video', parentId: '0',
          name: label, size: high ? 6500000000 : 1600000000);
      final owned = ShareFile(share: const ShareCandidate(shareId:'owned', name:'owned'),
          id: 'saved-$profile', parentId: 'folder-$profile', name: label,
          size: source.size, accountOwned: true);
      final evidence = SmartCandidate(source: profile, file: source.identity.id,
          slot: slot, label: label, bytes: source.size, state: EvidenceState.verified);
      final plan = SmartPreparationPlan(id: profile, account: api.account,
          content: show.key, target: slot);
      plan.inputs[slot] = source.identity.id;
      plan.media[slot] = owned.identity.id;
      if (pin) plan.manualChoices[slot] = source.identity.id;
      plan.tasks['future'] = 'ARCHIVE_SUBMISSION_UNCERTAIN';
      await memory.write('smart-prepare:v2:${api.account}:$profile:${show.key}', {
        'account': api.account, 'plan': plan.toJson(), 'files': [serializeSerialFile(source)],
        'media': {slot: serializeSerialFile(owned)}, 'candidates': [evidence.toJson()],
        'preparedCandidates': {slot: evidence.toJson()},
      });
      await EpisodeBindingStore(prefs, profile: profile).save(show.key, [
        EpisodeSourceBinding(contentKey: show.key, kind: show.contentType,
            share: owned.share, directoryFid: 'smart:${show.key}', directoryPath: 'fixture',
            extracted: true, confirmed: true, active: true, accountScope: api.account,
            preparedSlots: {owned.identity.id: slot}, snapshot: [EpisodeSnapshotFile(owned)]),
      ]);
    }
    await seed('dad', high: false, pin: true);
    await seed('daughter', high: true, pin: true);
    const journal = 'serial-archive:guard:v2:fixture-account';
    await memory.write(journal, {'state': 'UNKNOWN', 'pausedBy': 'legacy-job'});
    final before = Map.of(memory.data);
    SmartPreparationService viewer(String profile) =>
        SmartPreparationService(controller, show, EpisodeBindingStore(prefs, profile: profile));
    final dad = viewer('dad'), daughter = viewer('daughter'), mom = viewer('mom');
    try {
      await Future.wait([dad.restore(), daughter.restore(), mom.restore()]);
      expect(dad.selectedMedia[slot]?.id, 'saved-dad');
      expect(daughter.selectedMedia[slot]?.id, 'saved-daughter');
      expect(mom.selectedMedia[slot]?.id, 'saved-daughter');
      expect(mom.choices[slot]!.selected.dv, true);
      expect(mom.choices[slot]!.backups, hasLength(1));
      expect(mom.familyBinding!.snapshot, hasLength(2));
      expect(dad.plan!.tasks['future'], 'ARCHIVE_SUBMISSION_UNCERTAIN');
      expect(mom.plan, isNull);
      expect(memory.data, before);
      expect(api.saves, 0);
      expect(api.creates, 0);
    } finally {
      dad.suspend();
      daughter.suspend();
      mom.suspend();
      controller.dispose();
    }
  });
}