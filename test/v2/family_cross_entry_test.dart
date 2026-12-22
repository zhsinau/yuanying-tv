import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:flauncher/models/content_item.dart';
import 'package:flauncher/playback/episode_binding.dart';
import 'package:flauncher/playback/movie_watch_state.dart';
import 'package:flauncher/playback/resource.dart';
import 'package:flauncher/playback/serial_progress.dart';
import 'package:flauncher/playback/smart_preparation.dart';
import 'package:flauncher/playback/smart_preparation_service.dart';
import 'dev9_upgrade_integration_test.dart' as fixture;
import 'final_resolver_test.dart' as storage;

ContentItem show(String key, Map<String, String> ids) => ContentItem(
    id: key, title: '旧目录电视剧', isTv: true, overview: '', date: '2026', providerIds: ids);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  for (final scenario in ['mom-dad', 'same-profile', 'reverse-entry',
    'unrelated-corruption', 'different-account', 'conflicting-id', 'title-only', 'different-kind']) {
    test('family prepared media across metadata entry: $scenario', () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final memory = storage.Memory(), api = fixture.UpgradeApi();
      final watch = MovieWatchStateStore(prefs);
      final owner = fixture.Owner(prefs, watch, api, memory);
      // The old viewer prepared before TMDB configuration: no TMDB ID or watch metadata.
      final oldWork = scenario == 'reverse-entry'
          ? show('tmdb:tv:42', {'tmdb': '42'})
          : show('douban:old-series', {'douban': 'old-series'});
      final incoming = show(scenario == 'reverse-entry' ? 'douban:old-series' : 'tmdb:tv:42', switch (scenario) {
        'conflicting-id' => {'tmdb': '42', 'douban': 'another-series'},
        'title-only' => {'tmdb': '42'},
        _ => {'tmdb': '42', 'douban': 'old-series'},
      });
      final oldProfile = scenario == 'same-profile' ? 'dad' : 'mom';
      final account = scenario == 'different-account' ? 'other-account' : api.account;
      const share = ShareCandidate(shareId: 'original-share', name: '旧目录');
      final source = ShareFile(share: share, id: 'zip11', parentId: 'original',
          name: 'S01E11.4K.DV.zip', size: 6500000000);
      final owned = ShareFile(share: const ShareCandidate(shareId: 'owned', name: 'owned'),
          id: 'saved11', parentId: 'work-folder', name: 'S01E11.4K.DV.mkv',
          size: 6500000000, accountOwned: true);
      final candidate = SmartCandidate(source: share.shareId, file: source.identity.id,
          slot: '1:11', label: source.name, bytes: source.size, state: EvidenceState.verified);
      final plan = SmartPreparationPlan(id: 'old-plan', account: account, content: oldWork.key, target: '1:11');
      plan.inputs['1:11'] = source.identity.id;
      plan.media['1:11'] = owned.identity.id;
      plan.manualChoices['1:11'] = source.identity.id;
      plan.tasks['pending'] = 'ARCHIVE_SUBMISSION_UNCERTAIN';
      await memory.write('smart-prepare:v2:$account:$oldProfile:${oldWork.key}', {
        'account': account, 'plan': plan.toJson(),
        'files': [serializeSerialFile(source)], 'candidates': [candidate.toJson()],
        'preparedCandidates': {'1:11': candidate.toJson()},
        'media': {'1:11': serializeSerialFile(owned)},
      });
      final binding = EpisodeSourceBinding(
          contentKey: oldWork.key, kind: scenario == 'different-kind' ? 'variety' : 'tv', share: owned.share,
          directoryFid: 'smart:${oldWork.key}', directoryPath: '智能准备',
          accountScope: account, confirmed: true, active: true, extracted: true,
          preparedSlots: {owned.identity.id: '1:11'}, snapshot: [EpisodeSnapshotFile(owned)]);
      await EpisodeBindingStore(prefs, profile: oldProfile).save(oldWork.key, [binding]);
      final progress = SerialProgressContext.forFile(profile: oldProfile, content: oldWork,
          file: owned, binding: binding);
      await watch.recordSerial(progress, positionMs: 124000, durationMs: 1800000,
          resourceId: owned.identity.id);
      if (scenario == 'unrelated-corruption') {
        await prefs.setString('serial.bindings.v1:mom:unrelated', '{invalid');
      }
      final beforePrefs = {for (final key in prefs.getKeys()) key: prefs.get(key)};
      final beforeDisk = Map.of(memory.data);
      final reader = SmartPreparationService(owner, incoming, EpisodeBindingStore(prefs, profile: 'dad'));
      try {
        await reader.restore();
        await reader.restore();
        final allowed = ['mom-dad', 'same-profile', 'reverse-entry', 'unrelated-corruption'].contains(scenario);
        if (allowed) {
          expect(reader.selectedMedia['1:11']?.id, 'saved11');
          expect(reader.familyBinding?.contentKey, incoming.key);
          expect(reader.familyBinding?.preparedSlots[owned.identity.id], '1:11');
          expect(reader.choices['1:11']?.selected.file, source.identity.id);
        } else {
          expect(reader.selectedMedia, isEmpty);
          expect(reader.familyBinding, isNull);
        }
        expect(reader.plan, isNull, reason: 'Do not adopt another profile or alias preparation intent');
        expect(api.saves, 0);
        expect(api.creates, 0);
        expect(memory.data, beforeDisk, reason: 'Legacy journals and snapshots remain intact');
        expect({for (final key in prefs.getKeys()) key: prefs.get(key)}, beforePrefs);
      } finally {
        reader.suspend();
        owner.dispose();
      }
    });
  }
}
