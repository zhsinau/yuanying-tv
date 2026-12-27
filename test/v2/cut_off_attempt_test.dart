import 'package:flutter_test/flutter_test.dart';
import 'package:flauncher/models/content_item.dart';
import 'package:flauncher/playback/context_qualification.dart';
import 'package:flauncher/playback/pansou.dart';
import 'package:flauncher/playback/quark_workspace.dart';
import 'package:flauncher/playback/resource.dart';
import 'package:flauncher/playback/serial_archive_attempts.dart';
import 'package:flauncher/playback/serial_video_save.dart';
import 'archive_attempts_test.dart' as a;
import 'final_resolver_test.dart' as f;

const show = ContentItem(id: 'show', title: '测试电影', originalTitle: '', isTv: true, overview: '', date: '2026');

/// Quark that does (or never sees) one request whose answer is lost: what is
/// left behind when the TV is switched off at that moment.
class CutApi extends a.AttemptsApi {
  String? cutAt;
  bool arrives = true;
  final sent = <String, int>{};
  @override
  Future<Map<String, dynamic>> archiveApi(String path, Cancellation t,
      {Map<String, dynamic>? body, Map<String, String> params = const {}}) async {
    sent[path] = (sent[path] ?? 0) + 1;
    if (path != cutAt) return super.archiveApi(path, t, body: body, params: params);
    if (arrives) await super.archiveApi(path, t, body: body, params: params);
    throw const PlaybackFailure('TIMEOUT');
  }

  @override
  Future<List<ShareFile>> listOwned(ShareFile c, Cancellation t) async => [
        for (final r in await super.listOwned(c, t))
          if (video && r.name.endsWith('.zip'))
            ShareFile(share: r.share, id: r.id, parentId: r.parentId, name: '第2集.mkv', size: r.size,
                path: '/第2集.mkv', accountOwned: true)
          else r
      ];
  bool video = false;
  int deleted = 0;
  @override
  Future<void> deleteWorkspaceJob({required String account, required String rootFid, required String jobFid,
      required String jobName, required Cancellation cancellation, required Future<bool> Function() stillCollectable,
      String? parentRootFid, String? workName}) async {
    expect(await stillCollectable(), isTrue);
    scopes.remove(jobFid);
    deleted++;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() async {
    await ContextQualifier.load();
    SerialArchiveAttempts.restartForTest();
  });
  for (final stage in ['file', 'share/sharepage/save', 'archive/unarchive']) {
    for (final arrives in [true, false]) {
      test('zip cut off at $stage (${arrives ? 'arrived' : 'never arrived'}) goes on after a restart, not before', () async {
        final api = CutApi()..cutAt = stage..arrives = arrives, memory = f.Memory();
        Future<List<ShareFile>> run() => SerialArchiveAttempts(api, memory)
            .rescue(show, f.archive, Cancellation(), recoveryOnly: false, safeBatch: true);
        await expectLater(run(), throwsA(isA<PlaybackFailure>()));
        final before = api.sent[stage];
        expect(before, 1);
        api.cutAt = null;
        await expectLater(run(), throwsA(isA<PlaybackFailure>()));
        expect(api.sent[stage], before, reason: 'same run: never sent twice');
        SerialArchiveAttempts.restartForTest();
        expect(await run(), isNotEmpty);
        expect(api.scopes.length, 1, reason: 'one folder of its own');
        final writes = Map.of(api.sent);
        expect(await run(), isNotEmpty);
        for (final p in ['file', 'share/sharepage/save', 'archive/unarchive']) {
          expect(api.sent[p], writes[p]);
        }
      });
    }
  }
  for (final stage in ['share/sharepage/save', 'archive/unarchive', 'video']) {
    test('$stage cut off and never taken up again: gone after 30 days, and can be saved anew', () async {
      final api = CutApi()..video = stage == 'video'..cutAt = stage == 'video' ? 'share/sharepage/save' : stage;
      final memory = f.Memory();
      final source = ShareFile(share: f.share, id: 'e2', parentId: 'parent', name: '第2集.mkv', size: 9000000000,
          path: '/测试电影/第2集.mkv');
      Future<Object> run() => stage == 'video'
          ? SerialVideoSave(api, memory).save(show, source, Cancellation(), safeBatch: true)
          : SerialArchiveAttempts(api, memory).rescue(show, f.archive, Cancellation(), recoveryOnly: false, safeBatch: true);
      await expectLater(run(), throwsA(isA<PlaybackFailure>()));
      api.cutAt = null;
      SerialArchiveAttempts.restartForTest();
      final key = memory.data.keys.firstWhere((k) => k.startsWith('${QuarkWorkspace.registryKey}:'));
      Map row() => (memory.data[key]!['jobs'] as Map).values.single as Map;
      Future<void> collect() => QuarkWorkspace(api, memory).collectOne(Cancellation());
      void age(int days) => row()['lastUsed'] = DateTime.now().subtract(Duration(days: days)).toUtc().toIso8601String();
      age(29);
      await collect();
      expect(api.deleted, 0);
      age(31);
      await collect();
      expect(api.deleted, 1);
      expect(memory.data[key]!['jobs'], isEmpty);
      // The account's gate is not held by what is gone, and nothing of it is taken for the new save.
      // Attempts are numbered by the clock, which may not have moved on yet here.
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(await run(), isNotNull);
      expect(api.scopes.length, 1);
      expect(row()['state'], 'IDLE');
    });
  }

  for (final kind in ['video', 'zip']) {
    for (final arrives in [true, false]) {
      test('$kind cut off while its folder was made (${arrives ? 'made' : 'not made'}): no empty folder stays, and can be saved anew', () async {
        final api = CutApi()..video = kind == 'video'..cutAt = 'file'..arrives = arrives, memory = f.Memory();
        final source = ShareFile(share: f.share, id: 'e2', parentId: 'parent', name: '第2集.mkv', size: 9000000000,
            path: '/测试电影/第2集.mkv');
        Future<Object> run() => kind == 'video'
            ? SerialVideoSave(api, memory).save(show, source, Cancellation(), safeBatch: true)
            : SerialArchiveAttempts(api, memory).rescue(show, f.archive, Cancellation(), recoveryOnly: false, safeBatch: true);
        await expectLater(run(), throwsA(isA<PlaybackFailure>()));
        expect(api.scopes.length, arrives ? 1 : 0);
        api.cutAt = null;
        SerialArchiveAttempts.restartForTest();
        final key = memory.data.keys.firstWhere((k) => k.startsWith('${QuarkWorkspace.registryKey}:'));
        Map begun() => memory.data[key]!['begun'] as Map;
        Future<void> collect() => QuarkWorkspace(api, memory).collectOne(Cancellation());
        void age(int days) => (begun().values.single as Map)['at'] = DateTime.now().subtract(Duration(days: days)).toUtc().toIso8601String();
        age(29);
        await collect();
        expect(begun(), hasLength(1));
        age(31);
        await collect();
        expect(begun(), isEmpty);
        await collect();
        expect(api.deleted, arrives ? 1 : 0);
        expect(api.scopes, isEmpty);
        // Attempts are numbered by the clock, which may not have moved on yet here.
        await Future<void>.delayed(const Duration(milliseconds: 50));
        expect(await run(), isNotNull);
        expect(api.scopes.length, 1);
        expect(begun(), isEmpty, reason: 'registered: nothing left to look after');
        expect((memory.data[key]!['jobs'] as Map), hasLength(1));
      });
    }
  }

  test('a cut off save taken up again after a month is in use', () async {
    final api = CutApi()..cutAt = 'archive/unarchive', memory = f.Memory();
    Future<List<ShareFile>> run() => SerialArchiveAttempts(api, memory)
        .rescue(show, f.archive, Cancellation(), recoveryOnly: false, safeBatch: true);
    await expectLater(run(), throwsA(isA<PlaybackFailure>()));
    SerialArchiveAttempts.restartForTest();
    final key = memory.data.keys.firstWhere((k) => k.startsWith('${QuarkWorkspace.registryKey}:'));
    Map row() => (memory.data[key]!['jobs'] as Map).values.single as Map;
    row()['lastUsed'] = DateTime.now().subtract(const Duration(days: 31)).toUtc().toIso8601String();
    await expectLater(run(), throwsA(isA<PlaybackFailure>()));
    expect(QuarkWorkspace.collectable(row(), DateTime.now()), isFalse);
  });

  for (final stage in ['file', 'share/sharepage/save']) {
    for (final arrives in [true, false]) {
      test('video save cut off at $stage (${arrives ? 'arrived' : 'never arrived'}) goes on after a restart, not before', () async {
        final api = CutApi()..video = true..cutAt = stage..arrives = arrives, memory = f.Memory();
        final source = ShareFile(share: f.share, id: 'e2', parentId: 'parent', name: '第2集.mkv', size: 9000000000,
            path: '/测试电影/第2集.mkv');
        Future<ShareFile> run() => SerialVideoSave(api, memory).save(show, source, Cancellation(), safeBatch: true);
        await expectLater(run(), throwsA(isA<PlaybackFailure>()));
        api.cutAt = null;
        await expectLater(run(), throwsA(isA<PlaybackFailure>()));
        expect(api.sent[stage], 1, reason: 'same run: never sent twice');
        SerialArchiveAttempts.restartForTest();
        expect((await run()).parentId, api.scopes.keys.single);
        // A file that did arrive is used, not saved a second time.
        expect(api.saves, 1);
        expect((await run()).id, 'saved-1');
        expect(api.saves, 1);
      });
    }
  }
}
