import 'package:flauncher/playback/manual_episode_assignment.dart';
import 'package:flauncher/playback/resource.dart';
import 'package:flauncher/playback/serial_progress.dart';
import 'package:flauncher/playback/smart_preparation.dart';
import 'package:flauncher/playback/smart_preparation_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'smart_prepare_integration_test.dart' as base;
import 'variety_dead_source_fallback_test.dart' as v;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late SmartPreparationService smart;
  late String first, second;
  setUp(() async {
    (smart, _, first) = await v.fixture(['one'], {});
    second = smart.choices.keys.firstWhere((k) => k.contains('"2"'));
    // The last prepared programme is the first one, whatever was watched.
    smart.plan = SmartPreparationPlan(id: 'fixture', account: 'fixture-account',
        content: v.show.key, target: first);
  });

  Future<void> watched(int issue, {required bool finished}) {
    final file = base.Api.row('file-$issue', 'scope', '第$issue期.mkv');
    final context = SerialProgressContext.forFile(
        profile: smart.store.profile, content: v.show, file: file,
        assignment: ManualEpisodeAssignment(
            contentKey: v.show.key, kind: 'variety', episode: issue, file: file));
    return smart.service.watch.applySerialReceipt(context,
        positionMs: finished ? 3500000 : 1800000, durationMs: 3600000,
        completed: finished, resourceId: file.identity.id, expectedRevision: 0);
  }

  test('nothing watched: the last prepared programme', () {
    expect(smart.varietyCurrentSlot, first);
  });
  test('an unfinished programme wins over the last prepared one', () async {
    await watched(2, finished: false);
    expect(smart.varietyCurrentSlot, second);
  });
  test('after finishing one, the next; after the last, that one', () async {
    await watched(1, finished: true);
    expect(smart.varietyCurrentSlot, second);
    await watched(2, finished: true);
    expect(smart.varietyCurrentSlot, second);
  });
  test('progress kept under a file is matched by the prepared copy', () async {
    final ShareFile file = base.Api.row('owned-2', 'scope', '无法识别.mkv');
    smart.selectedMedia[second] = file;
    await smart.service.watch.applySerialReceipt(
        SerialProgressContext.forFile(
            profile: smart.store.profile, content: v.show, file: file),
        positionMs: 1800000, durationMs: 3600000,
        resourceId: file.identity.id, expectedRevision: 0);
    expect(smart.varietyCurrentSlot, second);
  });
}
