import 'package:flauncher/playback/archive_rescue.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flauncher/playback/smart_zip_cleanup.dart';
import 'package:flauncher/playback/serial_archive_attempts.dart';
import 'package:flauncher/playback/resource.dart';
import 'package:flauncher/playback/pansou.dart';
import 'final_resolver_test.dart' as f;
import 'archive_attempts_test.dart' as a;
import 'archive_batch_recovery_test.dart' show show;

class DeleteApi extends a.AttemptsApi {
  int deletes = 0;
  bool lost = false;
  @override
  Future<void> deletePreparedZip(
      ShareFile media, String account, Cancellation token,
      {required Future<void> Function(String?) receipt}) async {
    expect(account, 'fixture-account');
    final p = media.provenance!;
    expect(saved[p.scopeFid], p.savedArchiveFid);
    deletes++;
    saved.remove(p.scopeFid);
    if (lost) throw const PlaybackFailure('TIMEOUT');
    await receipt('delete-one');
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('strict eligible movie ZIP reuses the durable isolated receipt protocol',()async{
    final api=DeleteApi(),memory=f.Memory();expect(ArchiveRescue.eligible(f.movie,f.archive),true);
    final files=await SerialArchiveAttempts(api,memory).rescue(f.movie,f.archive,Cancellation(),recoveryOnly:false,safeBatch:true);
    expect(files.single.accountOwned,true);expect(files.single.provenance!.movieKey,f.movie.key);expect(api.saves,1);expect(api.extracts,1);
  });
  test(
      'published ZIP cleanup is idempotent and original archive recovery no longer depends on deleted ZIP',
      () async {
    final api = DeleteApi(), memory = f.Memory();
    final output = await a.run(api, memory);
    expect(output.length, 1);
    final media = output.single, cleanup = SmartZipCleanup(api, memory);
    await cleanup.clean(media, 'fixture-account', show.key, Cancellation());
    expect(api.deletes, 1);
    await cleanup.clean(media, 'fixture-account', show.key, Cancellation());
    expect(api.deletes, 1);
    final restored = await a.run(api, memory, readOnly: true);
    expect(restored.single.id, media.id);
    expect(api.saves, 1);
    expect(api.extracts, 1);
  });
  test(
      'DELETE UNKNOWN is read-only reconciled; no duplicate delete or cloud writes',
      () async {
    final api = DeleteApi()..lost = true, memory = f.Memory();
    final media = (await a.run(api, memory)).single;
    final cleanup = SmartZipCleanup(api, memory);
    await expectLater(
        cleanup.clean(media, 'fixture-account', show.key, Cancellation()),
        throwsA(isA<PlaybackFailure>()));
    await cleanup.clean(media, 'fixture-account', show.key, Cancellation());
    expect(api.deletes, 1);
    await expectLater(
        cleanup.clean(media, 'other-account', show.key, Cancellation()),
        throwsA(isA<PlaybackFailure>()));
    expect(api.deletes, 1);
  });
}
