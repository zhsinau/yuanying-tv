import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:flauncher/playback/episode_binding.dart';
import 'package:flauncher/playback/movie_watch_state.dart';
import 'package:flauncher/playback/quark_workspace.dart';
import 'package:flauncher/playback/resource.dart';
import 'package:flauncher/playback/smart_preparation.dart';
import 'package:flauncher/playback/smart_preparation_service.dart';
import 'smart_prepare_integration_test.dart' as base;
import 'final_resolver_test.dart' as f;

Future<void> settle(SmartPreparationService smart) async {
  for (var i = 0; i < 100; i++) {
    await pumpEventQueue();
    if (smart.selectedMedia.containsKey('1:20')) return;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  for (final scenario in ['safe', 'unknown', 'manual', 'no-backup', 'mirror']) {
    final state = scenario == 'unknown' ? 'ARCHIVE_SUBMISSION_UNCERTAIN' : 'ARCHIVE_PRECHECK_NETWORK';
    test('persisted precheck recovery: $scenario', () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance(), memory = f.Memory();
      final api = base.Api()..lastEpisode = 19;
      await memory.write('${QuarkWorkspace.registryKey}:fixture-account', {'rootFid': 'root', 'jobs': {}});
      final controller = base.Controller(prefs, MovieWatchStateStore(prefs), api, memory);
      final store = EpisodeBindingStore(prefs);
      final smart = SmartPreparationService(controller, base.work, store);
      try {
        await smart.prepare(slot: '1:19');
        final primary = ShareFile(share: base.share, id: 'blocked20', parentId: '0',
            name: 'S01E20.zip', size: 6000000000);
        final backup = ShareFile(share: const ShareCandidate(shareId: 'independent', name: '嫁金钗 2026 4K HDR'),
            id: scenario == 'mirror' ? primary.id : 'episode20', parentId: '0',
            name: scenario == 'mirror' ? primary.name : 'S01E20.mkv', size: 6000000000);
        SmartCandidate candidate(ShareFile file, String label) => SmartCandidate(
            source: '${file.share.shareId}:0', file: file.identity.id, slot: '1:20',
            label: label, bytes: file.size, zip: file.name.endsWith('.zip'), state: EvidenceState.verified);
        final a = candidate(primary, '4K DV'), b = candidate(backup, '4K HDR');
        final saved = memory.data[smart.key]!;
        saved['files'] = [...saved['files'] as List, serializeSerialFile(primary), serializeSerialFile(backup)];
        saved['candidates'] = [...saved['candidates'] as List, a.toJson(), if (scenario != 'no-backup') b.toJson()];
        saved['chosen']['1:20'] = a.file;
        saved['plan']['tasks']['1:20'] = state;
        saved['plan']['attempts'][a.file] = 3;
        if (scenario == 'manual') saved['plan']['manualChoices']['1:20'] = a.file;
        saved['plan']['watch'] = {'activeMs': 310000, 'confirmed': true, 'totals': {'fixture': 310000}};
        final restored = SmartPreparationService(controller, base.work, store);
        await restored.restore();
        final owner = Object();
        restored.attachView(owner);
        await settle(restored);
        if (scenario == 'safe') {
          expect(restored.selectedMedia, contains('1:20'), reason: restored.batch?.error);
          expect(restored.plan!.inputs['1:20'], b.file);
          expect(restored.plan!.attempts[a.file], 3);
          expect(restored.plan!.fallbackUsed, contains('1:20'));
          expect(api.saves, 2);
          await restored.afterPlayback(restored.plan!.revision);
          await restored.batch?.completion;
          expect(api.saves, 2);
          final reopened = SmartPreparationService(controller, base.work, store);
          await reopened.restore();
          expect(reopened.plan!.inputs['1:20'], b.file);
          expect(reopened.selectedMedia, contains('1:20'));
        } else {
          expect(restored.selectedMedia, isNot(contains('1:20')));
          expect(restored.plan!.fallbackUsed, isNot(contains('1:20')));
          expect(api.saves, 1);
          if (scenario != 'unknown') expect(restored.queueStatus, contains('ZIP提交前网络检查失败'));
        }
        restored.detachView(owner);
        await restored.batch?.completion;
      } finally {
        controller.dispose();
      }
    });
  }
}
