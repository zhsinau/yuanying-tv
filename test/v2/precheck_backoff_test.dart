import 'dart:async';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:flauncher/playback/episode_binding.dart';
import 'package:flauncher/playback/movie_watch_state.dart';
import 'package:flauncher/playback/pansou.dart';
import 'package:flauncher/playback/quark_workspace.dart';
import 'package:flauncher/playback/resource.dart';
import 'package:flauncher/playback/smart_preparation.dart';
import 'package:flauncher/playback/smart_preparation_service.dart';
import 'package:flauncher/playback/serial_archive_attempts.dart';
import 'smart_prepare_integration_test.dart' as base;
import 'final_resolver_test.dart' as f;

class Api extends base.Api {
  int zipLast = 20;
  Api() { lastEpisode = 19; }
  @override
  Future<SerialDirectoryListing> listSerialDirectory(ShareCandidate share, String parent, String path,
      Cancellation token, {int maxPages = 4}) async {
    final rows = await super.listSerialDirectory(share, parent, path, token, maxPages: maxPages);
    return SerialDirectoryListing([...rows.files,
      for (var i = 20; i <= zipLast; i++)
        ShareFile(share: share, id: 'zip$i', parentId: parent, name: 'S01E$i.zip',
            size: 6000000000, path: '$path/S01E$i.zip')]);
  }
}

class Probe extends SmartPreparationService {
  int checks = 0;
  bool healthy = true;
  final entered = Completer<void>();
  Completer<void>? gate;
  Probe(super.service, super.target, super.store, {required super.now});
  @override
  Future<void> verifyArchiveAvailability(ShareFile file, Cancellation token) async {
    checks++;
    if (!entered.isCompleted) entered.complete();
    await gate?.future;
    token.check();
    if (!healthy) throw const PlaybackFailure('NETWORK_TIMEOUT');
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('recovery backoff is durable and capped', () {
    final now = DateTime.utc(2026, 11, 11);
    final r = PrecheckRecovery(now)..failed(now);
    expect(r.nextCheck.difference(now), const Duration(minutes: 5));
    r.checked(r.nextCheck, healthy: false, total: 3);
    final last = r.lastCheck!;
    expect(r.nextCheck.difference(last), const Duration(minutes: 15));
    r.checked(r.nextCheck, healthy: false, total: 3);
    expect(r.nextCheck.difference(r.lastCheck!), const Duration(minutes: 60));
    final restored = PrecheckRecovery.fromJson(r.toJson());
    expect(restored.toJson(), r.toJson());
    restored.checked(restored.nextCheck, healthy: true, total: 3);
    expect(restored.attemptBase, 3);
    expect(restored.lastFailure, now);
  });

  for (final scenario in ['healthy', 'failure', 'receipt', 'orphan', 'cancel', 'prepared', 'legacy-prepared', 'cap']) {
    test('read-only recovery window: $scenario', () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance(), memory = f.Memory();
      final api = Api();
      final prepared = scenario.endsWith('prepared');
      if (prepared) api.lastEpisode = 20;
      if (scenario == 'cap') api.zipLast = 22;
      await memory.write('${QuarkWorkspace.registryKey}:fixture-account', {'rootFid': 'root', 'jobs': {}});
      final controller = base.Controller(prefs, MovieWatchStateStore(prefs), api, memory);
      final store = EpisodeBindingStore(prefs);
      var now = DateTime.utc(2026, 11, 11);
      final smart = Probe(controller, base.work, store, now: () => now);
      final owner = Object();
      smart.attachView(owner);
      try {
        await smart.prepare(slot: '1:19');
        if (prepared) {
          await smart.prepare(slot: '1:20');
          smart.plan!.watch.record(session: 'confirmed', total: 310000, valid: true);
        }
        final before = api.saves;
        final activeBefore = smart.plan!.inputs['1:20'];
        final choice = smart.choices['1:20']!;
        final failed = [choice.selected, ...choice.backups].firstWhere((c) => c.zip);
        smart.plan!.attempts[failed.file] = 3;
        smart.plan!.tasks['1:20'] = 'ARCHIVE_PRECHECK_NETWORK';
        if (scenario == 'cap') {
          for (final slot in ['1:21', '1:22']) {
            smart.plan!.tasks[slot] = 'ARCHIVE_PRECHECK_NETWORK';
            smart.plan!.attempts[smart.choices[slot]!.selected.file] = 3;
          }
        }
        if (scenario == 'legacy-prepared') {
          smart.plan!.tasks['1:20'] = 'RECOVERED';
          smart.plan!.fallbackUsed.add('1:20');
        }
        await smart.discover(owner: owner);
        expect(smart.checks, 0);
        expect(smart.discoveryDue, isFalse);
        now = now.add(const Duration(minutes: 5));
        expect(smart.discoveryDue, isTrue);
        final journalKey = SerialArchiveAttempts.sourceKey('fixture-account', smart.files[failed.file]!);
        if (scenario == 'receipt') {
          await memory.write(journalKey, {'schema': 2, 'attempts': [{'journal': 'unknown'}]});
        }
        if (scenario == 'orphan') {
          memory.data['${QuarkWorkspace.registryKey}:fixture-account']!['jobs']['pending'] =
              {'journalKey': '$journalKey:attempt:missing'};
        }
        smart.healthy = scenario != 'failure';
        if (scenario == 'cancel') smart.gate = Completer<void>();
        final scan = smart.discover(owner: owner);
        if (scenario == 'cancel') {
          await smart.entered.future;
          smart.detachView(owner);
          smart.gate!.complete();
        }
        await scan;
        expect(api.saves, before);
        expect(smart.plan!.attempts[failed.file], 3);
        final row = memory.data[smart.key]!['precheckRecovery'][failed.file] as Map;
        expect(row['attemptBase'], scenario == 'healthy' || prepared || scenario == 'cap' ? 3 : 0);
        if (prepared) expect(smart.plan!.inputs['1:20'], activeBefore);
        if (scenario == 'legacy-prepared') expect(row['lastFailure'], isNull);
        if (scenario == 'receipt' || scenario == 'orphan') {
          expect(smart.checks, 0);
          if (scenario == 'receipt') expect(memory.data[journalKey]!['attempts'], [{'journal': 'unknown'}]);
        } else {
          expect(smart.checks, scenario == 'cap' ? 2 : 1);
        }
        if (scenario != 'cancel' && scenario != 'cap') {
          await smart.discover(owner: owner);
          expect(smart.checks, ['receipt', 'orphan'].contains(scenario) ? 0 : 1);
          final restarted = Probe(controller, base.work, store, now: () => now);
          await restarted.restore();
          final another = Object();
          restarted.attachView(another);
          await restarted.discover(owner: another);
          expect(restarted.checks, 0);
          expect(api.saves, before);
          restarted.detachView(another);
        }
      } finally {
        smart.detachView(owner);
        controller.dispose();
      }
    });
  }
}
