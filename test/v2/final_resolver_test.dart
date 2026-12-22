import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flauncher/models/content_item.dart';
import 'package:flauncher/playback/archive_rescue.dart';
import 'package:flauncher/playback/candidate_plausibility.dart';
import 'package:flauncher/playback/context_qualification.dart';
import 'package:flauncher/playback/discovery_storage.dart';
import 'package:flauncher/playback/pansou.dart';
import 'package:flauncher/playback/pooled_transport.dart';
import 'package:flauncher/playback/provenance_qualification.dart';
import 'package:flauncher/playback/quark_resolver.dart';
import 'package:flauncher/playback/release_semantics.dart';
import 'package:flauncher/playback/resource.dart';
import 'package:flauncher/playback/frozen_movie_sources.dart';
import 'package:flauncher/playback/movie_session.dart';
import 'package:flauncher/playback/media_readiness.dart';
import 'package:flauncher/playback/local_range_proxy.dart';

const movie = ContentItem(
    id: 'film',
    title: '测试电影',
    originalTitle: 'Test Movie',
    isTv: false,
    overview: '',
    date: '2026',
    runtimeMinutes: 120);
const share =
    ShareCandidate(shareId: 'share', name: '测试电影 2026', source: 'site8');

class Memory extends ResourceDiscoveryStorage {
  final data = <String, Map<String, dynamic>>{};
  @override
  Future<Map<String, dynamic>?> read(String key) async => data[key];
  @override
  Future<Map<String, dynamic>?> readCritical(String key) async => read(key);
  @override
  Future<void> write(String key, Map<String, dynamic> value) async {
    data[key] = jsonDecode(jsonEncode(value));
  }
}

ResourceProvenance provenance(
        {String title = '测试电影 2026', String parent = '/测试电影 2026/'}) =>
    ResourceProvenance(
        movieKey: movie.key,
        movieYear: '2026',
        shareId: 'share',
        sourceTitle: title,
        movieParent: parent,
        originalArchiveFid: 'original',
        savedArchiveFid: 'saved',
        saveTaskId: 'save-task',
        unarchiveTaskId: 'extract-task',
        scopeFid: 'scope',
        generatedFid: 'generated');
ShareFile media(
        {String name = '片源.mkv',
        String path = '/片源/片源.mkv',
        ResourceProvenance? p,
        double duration = 7200,
        bool owned = true,
        List<String> ancestry = const ['generated']}) =>
    ShareFile(
        share: share,
        id: 'video',
        parentId: 'generated',
        name: name,
        path: path,
        size: 20000000000,
        duration: duration,
        accountOwned: owned,
        provenance: p,
        ancestorFids: ancestry);
const archive = ShareFile(
    share: share,
    id: 'original',
    parentId: 'parent',
    name: '简称.zip',
    path: '/测试电影 2026/简称.zip',
    size: 20000000000);

class ArchiveApi extends QuarkShareResolver {
  @override Future<String?> workspaceAccount() async => "fixture-account";
  final calls = <String>[];
  bool wrongOutput = false, pending = false, unknownSubmit = false;
  bool omittedFinalOrigin = false, wrongOrigin = false, wrongTask = false;
  @override
  Future<bool> loggedIn() async => true;
  @override
  Future<Map<String, dynamic>> archiveShareAccess(
          ShareFile file, Cancellation c) async =>
      {'stoken': 'private', 'fileToken': 'private'};
  @override
  Future<Map<String, dynamic>> archiveApi(String path, Cancellation token,
      {Map<String, dynamic>? body,
      Map<String, String> params = const {}}) async {
    token.check();
    calls.add(path);
    switch (path) {
      case 'file':
        return {
          'data': {'fid': body?['dir_path'] == '/YUANYING' ? 'root' : 'scope'}
        };
      case 'share/sharepage/save':
        if (unknownSubmit) throw const PlaybackFailure('TIMEOUT');
        return {
          'data': {'task_id': 'save-task'}
        };
      case 'archive/preview_tree':
        return {
          'data': {
            'finish': true,
            'total_file_count': 1,
            'total_file_size': 20000000000,
            'file_list': [
              {'file_name': '片源.mkv'}
            ]
          }
        };
      case 'archive/unarchive':
        return {
          'data': {'task_id': 'extract-task'}
        };
      case 'task':
        if (pending) {
          token.cancel();
          throw const PlaybackFailure('CANCELLED');
        }
        if (params['task_id'] == 'save-task')
          return {
            'data': {
              'task_id': 'save-task',
              'status': 2,
              'save_as': {
                'to_pdir_fid': 'scope',
                'save_as_top_fids': ['saved']
              }
            }
          };
        return {
          'data': {
            'task_id': wrongTask ? 'unrelated-task' : 'extract-task',
            'status': 2,
            'unarchive_result': {
              if (!omittedFinalOrigin) 'origin_fid': wrongOrigin ? 'other' : 'saved',
              'list': [
                {
                  'fid': 'generated',
                  'pdir_fid': wrongOutput ? 'wrong' : 'scope',
                  'dir': true,
                  'file_name': '片源'
                }
              ]
            }
          }
        };
      default:
        throw StateError(path);
    }
  }

  @override
  Future<List<ShareFile>> listOwned(ShareFile c, Cancellation t) async {
    t.check();
    if (c.parentId == 'scope')
      return [
        const ShareFile(
            share: share,
            id: 'saved',
            parentId: 'scope',
            name: '简称.zip',
            size: 20000000000,
            accountOwned: true),
        if (calls.contains('archive/unarchive'))
          const ShareFile(
              share: share,
              id: 'generated',
              parentId: 'scope',
              name: '片源',
              size: 0,
              directory: true,
              accountOwned: true)
      ];
    return [media(p: c.provenance)];
  }
}

class RescueSources extends FrozenMovieSources {
  final bool deepDirect;
  RescueSources(this.deepDirect);
  @override
  Future<List<ShareCandidate>> search(MovieSourceSpec spec, ContentItem movie,
      Cancellation token, String owner) async {
    if (spec.id == 'site2') return [share];
    if (spec.deep && spec.id == 'site8' && deepDirect)
      return [
        const ShareCandidate(
            shareId: 'direct', name: '测试电影 2026', source: 'site8')
      ];
    return [];
  }
}

class RateThenLateSource extends FrozenMovieSources {
  final gate = Completer<void>();
  @override
  Future<List<ShareCandidate>> search(MovieSourceSpec spec, ContentItem m,
      Cancellation token, String owner) async {
    if (spec.id == 'site1') throw const PlaybackFailure('RATE_LIMITED');
    if (spec.id == 'site2') {
      await gate.future;
      token.check();
      return [
        const ShareCandidate(
            shareId: 'direct', name: '测试电影 2026', source: 'site2')
      ];
    }
    return [];
  }
}

class RescueInspector extends ArchiveApi {
  @override
  Future<List<ShareFile>> inspectMovie(
      ShareCandidate c, Cancellation t, int Function(String) rank,
      {bool Function(List<ShareFile>)? stopWhen}) async {
    t.check();
    if (c.shareId == 'direct')
      return [
        ShareFile(
            share: c,
            id: 'direct-main',
            parentId: '0',
            name: 'Test.Movie.2026.1080p.WEB-DL.mkv',
            size: 20000000000,
            duration: 7200)
      ];
    return [archive];
  }

  @override
  Future<ResolvedMedia> resolveShare(ShareFile f, Cancellation token) async {
    token.check();
    return ResolvedMedia(
        file: f,
        upstream: Uri.https('example.invalid', '/media'),
        headers: {},
        refresh: (_) => throw StateError('unused'));
  }
}

class VerifiedBytes extends MediaReadiness {
  final bool fail;
  VerifiedBytes({this.fail = false});
  @override
  Future<void> verify(ResolvedMedia m, Cancellation t) async {
    t.check();
    if (fail) throw const PlaybackFailure('RANGE_FAILED');
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(ContextQualifier.load);
  test(
      'capture labels reject while transport-stream suffix and legal title letters survive',
      () {
    for (final word in [
      'HDTS',
      'TC中字',
      'CAM',
      'HDTC',
      'telesync',
      'telecine',
      'TS.1080p'
    ])
      expect(ReleaseSemantics.capture('Test.Movie.2026.$word.mp4'), true,
          reason: word);
    for (final name in [
      'Test.Movie.2026.1080p.ts',
      'A计划.1080p.mkv',
      'F1.2025.mp4',
      'K-19.2002.mkv',
      'X战警.1080p.mkv'
    ]) expect(ReleaseSemantics.capture(name), false, reason: name);
    final bad = media(name: 'Test.Movie.2026.HDTS.mp4');
    expect(ContextQualifier.qualify(movie, bad, [bad]).confirmed, false);
    final good = media(name: 'Test.Movie.2026.1080p.ts');
    expect(ContextQualifier.qualify(movie, good, [good]).confirmed, true);
  });
  test(
      'cheap rank distinguishes title/adaptation, animation and explicit other media',
      () {
    const novel = ContentItem(
        id: 'novel',
        title: '小说家的电影',
        originalTitle: '',
        isTv: false,
        overview: '',
        date: '2022');
    expect(ReleaseSemantics.otherMedia(novel, '小说家的电影 2022 1080p'), false);
    expect(ReleaseSemantics.otherMedia(movie, '测试电影 根据小说改编 WEB-DL'), false);
    expect(ReleaseSemantics.otherMedia(movie, '测试电影 动画电影 WEB-DL'), false);
    expect(ReleaseSemantics.otherMedia(movie, '测试电影 漫画资源 epub'), true);
    expect(
        CandidatePlausibility.rank(
                movie,
                const ShareCandidate(
                    shareId: 'small', name: '测试电影 2026 4K 3KB'))
            .credible,
        false);
    final rows = CandidatePlausibility.select(movie, [
      const ShareCandidate(shareId: 'arc', name: '测试电影 2026 4K.zip'),
      const ShareCandidate(shareId: 'direct', name: '测试电影 2026 1080p WEB-DL'),
      const ShareCandidate(shareId: 'direct', name: 'duplicate')
    ]);
    expect(rows.map((c) => c.shareId), ['direct', 'arc']);
  });
  test(
      'provenance recovers abbreviated single feature without borrowing quality',
      () {
    final f = media(p: provenance());
    expect(ContextQualifier.qualify(movie, f, [f]).confirmed, false);
    final q = ProvenanceQualification.qualify(movie, f, [f]);
    expect(q.confirmed, true);
    expect(q.tier, 'UNKNOWN');
    expect(q.reasons, contains('CONTINUOUS_ARCHIVE_SINGLE_FEATURE_PROVENANCE'));
  });
  test(
      'provenance never hides year, sequel, series, foreign title or runtime conflicts',
      () {
    for (final name in [
      'Test.Movie.2025.mkv',
      'Test.Movie.S01E01.mkv',
      'Other.Film.2026.mkv',
      'Test.Movie.Part.2.2026.mkv',
      'Test.Movie.HDTS.mp4',
      '千与千寻.2026.mkv'
    ]) {
      final f = media(name: name, path: '/片源/$name', p: provenance());
      final sequelTarget = ContentItem.fromJson({
        ...movie.toJson(),
        'title': '测试电影3',
        'originalTitle': 'Test Movie Part 3'
      });
      final q = ProvenanceQualification.qualify(
          name.contains('Part.2') ? sequelTarget : movie, f, [f]);
      expect(q.confirmed, false, reason: name);
    }
    final short = media(p: provenance(), duration: 1800);
    expect(ProvenanceQualification.qualify(movie, short, [short]).confirmed,
        false);
  });
  test(
      'collection, missing lineage and multiple features cannot inherit identity',
      () {
    for (final f in [
      media(p: provenance(parent: '/测试电影合集/')),
      media(p: provenance(), ancestry: []),
      media(p: provenance(), owned: false)
    ]) expect(ProvenanceQualification.qualify(movie, f, [f]).confirmed, false);
    final f = media(p: provenance()),
        second = ShareFile(
            share: share,
            id: 'other',
            parentId: 'generated',
            name: '另一部.mkv',
            size: 19000000000,
            duration: 7300);
    expect(ProvenanceQualification.qualify(movie, f, [f, second]).confirmed,
        false);
  });
  test(
      'archive-only long parent typo fusion stays bounded and hard conflicts veto it',
      () {
    const t = ContentItem(
        id: 'long',
        title: '美丽星空的秘密',
        isTv: false,
        overview: '',
        date: '2026',
        runtimeMinutes: 120);
    expect(ContextQualifier.provenanceParentMatch(t.title, '/美丽星空的密谜/'), true);
    expect(ContextQualifier.provenanceParentMatch(t.title, '/美丽山海的密谜/'), false);
    expect(ContextQualifier.provenanceParentMatch('星空', '/心控/'), false);
    expect(ContextQualifier.provenanceParentMatch('A计划', '/计划A/'), false);
    final p = ResourceProvenance(
        movieKey: t.key,
        movieYear: t.year,
        shareId: 'share',
        sourceTitle: '美丽星空的秘密 2026',
        movieParent: '/美丽星空的密谜/',
        originalArchiveFid: 'o',
        savedArchiveFid: 's',
        saveTaskId: 'st',
        unarchiveTaskId: 'ut',
        scopeFid: 'scope',
        generatedFid: 'generated');
    final f = media(p: p), q = ProvenanceQualification.qualify(t, f, [f]);
    expect(q.confirmed, true);
    final wrong = media(
        p: p, name: 'Other.Movie.2025.mkv', path: '/Other.Movie.2025.mkv');
    expect(ProvenanceQualification.qualify(t, wrong, [wrong]).confirmed, false);
  });
  test(
      'normal archive task output drives own fid traversal and resume does not resubmit',
      () async {
    final api = ArchiveApi(),
        s = Memory(),
        r = ArchiveRescue(ArchiveApi(), Memory());
    expect(ArchiveRescue.eligible(movie, archive), true);
    final rescue = ArchiveRescue(api, s);
    final files = await rescue.rescue(movie, archive, Cancellation());
    expect(files.single.provenance!.continuous, true);
    expect(files.single.accountOwned, true);
    expect(
        ProvenanceQualification.qualify(movie, files.single, files).confirmed,
        true);
    await rescue.rescue(movie, archive, Cancellation());
    expect(api.calls.where((p) => p == 'share/sharepage/save').length, 1);
    expect(api.calls.where((p) => p == 'archive/unarchive').length, 1);
    expect(jsonEncode(s.data), isNot(contains('private')));
    expect(r, isNotNull);
  });
  test('completed Quark task may omit origin while retaining bound task and scope', () async {
    final api = ArchiveApi()..omittedFinalOrigin = true;
    final rescue = ArchiveRescue(api, Memory());
    expect((await rescue.rescue(movie, archive, Cancellation())).single.accountOwned, true);
    await rescue.rescue(movie, archive, Cancellation());
    expect(api.calls.where((p) => p == 'archive/unarchive').length, 1);
    expect(api.calls.where((p) => p == 'share/sharepage/save').length, 1);
  });
  test('explicit wrong origin is rejected even for the correct task', () async {
    final api = ArchiveApi()..wrongOrigin = true;
    await expectLater(ArchiveRescue(api, Memory()).rescue(movie, archive, Cancellation()),
        throwsA(isA<PlaybackFailure>()));
  });
  test('missing origin never permits an unrelated task result', () async {
    final api = ArchiveApi()..wrongTask = true..omittedFinalOrigin = true;
    await expectLater(ArchiveRescue(api, Memory()).rescue(movie, archive, Cancellation()),
        throwsA(isA<PlaybackFailure>()));
  });
  test('task wrong destination cannot produce inherited resource', () async {
    final api = ArchiveApi()..wrongOutput = true;
    await expectLater(
        ArchiveRescue(api, Memory()).rescue(movie, archive, Cancellation()),
        throwsA(isA<PlaybackFailure>()));
  });
  test(
      'uncertain save submission is journaled and never automatically duplicated',
      () async {
    final api = ArchiveApi()..unknownSubmit = true, s = Memory();
    final rescue = ArchiveRescue(api, s);
    await expectLater(rescue.rescue(movie, archive, Cancellation()),
        throwsA(isA<PlaybackFailure>()));
    api.unknownSubmit = false;
    await expectLater(rescue.rescue(movie, archive, Cancellation()),
        throwsA(isA<PlaybackFailure>()));
    expect(api.calls.where((p) => p == 'share/sharepage/save').length, 1);
  });
  test('client polling cancellation retains submitted task for a later resume',
      () async {
    final api = ArchiveApi()..pending = true, s = Memory();
    final rescue = ArchiveRescue(api, s);
    await expectLater(rescue.rescue(movie, archive, Cancellation()),
        throwsA(isA<PlaybackFailure>()));
    api.pending = false;
    expect((await rescue.rescue(movie, archive, Cancellation())).length, 1);
    expect(api.calls.where((p) => p == 'share/sharepage/save').length, 1);
  });
  test(
      'unknown account-side task blocks a different archive instead of creating a save storm',
      () async {
    final api = ArchiveApi()..unknownSubmit = true, s = Memory();
    final rescue = ArchiveRescue(api, s);
    await expectLater(rescue.rescue(movie, archive, Cancellation()),
        throwsA(isA<PlaybackFailure>()));
    api.unknownSubmit = false;
    const other = ShareFile(
        share: share,
        id: 'another',
        parentId: 'parent',
        name: '另一个.zip',
        path: '/测试电影 2026/另一个.zip',
        size: 20000000000);
    await expectLater(rescue.rescue(movie, other, Cancellation()),
        throwsA(isA<PlaybackFailure>()));
    expect(api.calls.where((p) => p == 'share/sharepage/save').length, 1);
  });
  test(
      'expanded direct discovery precedes archive submission and direct success avoids save',
      () {
    fakeAsync((a) {
      final sources = RescueSources(true),
          api = RescueInspector(),
          bytes = VerifiedBytes();
      final session =
          MovieSession('direct-first', movie, api, sources, bytes, Memory());
      session.start();
      a.flushMicrotasks();
      a.elapse(const Duration(seconds: 3));
      a.flushMicrotasks();
      expect(session.defaultResource?.file.id, 'direct-main');
      expect(api.calls, isEmpty);
      session.dispose();
      sources.close();
      bytes.close();
      a.flushMicrotasks();
    });
  });
  test(
      'provider audit records rate limit independently and never terminates ahead of a pending source',
      () {
    fakeAsync((a) {
      final sources = RateThenLateSource(),
          api = RescueInspector(),
          bytes = VerifiedBytes();
      final session =
          MovieSession('terminal-audit', movie, api, sources, bytes, Memory());
      session.start();
      a.flushMicrotasks();
      a.elapse(const Duration(seconds: 3));
      a.flushMicrotasks();
      expect(session.state, MovieResourceState.searching);
      expect(session.providerTerminalStates['site1:fast'], 'RATE_LIMITED');
      expect(session.providerTerminalStates['site2:fast'], 'RUNNING');
      expect(session.providerTerminalStates['site8:deep'], 'NOT_LAUNCHED');
      sources.gate.complete();
      a.flushMicrotasks();
      expect(session.defaultResource?.file.id, 'direct-main');
      expect(session.providerTerminalStates['site2:fast'], 'SUCCESS');
      session.dispose();
      sources.close();
      bytes.close();
      a.flushMicrotasks();
    });
  });
  test(
      'movie archive discovery is read-only; explicit actions remain available without automatic cloud work',
      () {
    fakeAsync((a) {
      final sources = RescueSources(false),
          api = RescueInspector(),
          bytes = VerifiedBytes();
      final session =
          MovieSession('rescue', movie, api, sources, bytes, Memory());
      session.start();
      a.flushMicrotasks();
      a.elapse(const Duration(seconds: 3));
      a.flushMicrotasks();
      expect(session.defaultResource, isNull);
      expect(session.manualArchives,isNotEmpty);
      expect(api.calls.where((p) => p == 'share/sharepage/save'), isEmpty);
      expect(api.calls.where((p) => p == 'archive/unarchive'), isEmpty);
      session.moreResources();
      a.flushMicrotasks();
      a.elapse(const Duration(seconds: 1));
      a.flushMicrotasks();
      expect(api.calls.where((p) => p == 'archive/unarchive'), isEmpty);
      session.dispose();
      sources.close();
      bytes.close();
      a.flushMicrotasks();
    });
  });
  test('explicit archive strict-byte failure never publishes a fake READY or retries server task',() async {
    final api=RescueInspector(),bytes=VerifiedBytes(fail:true),memory=Memory();
    final rescue=ArchiveRescue(api,memory),token=Cancellation();
    final owned=await rescue.rescue(movie,archive,token);
    expect(ProvenanceQualification.qualify(movie,owned.single,owned).confirmed,true);
    await expectLater(bytes.prepare(api,owned.single,token),throwsA(isA<PlaybackFailure>().having((e)=>e.kind,'kind','RANGE_FAILED')));
    final retry=await rescue.rescue(movie,archive,Cancellation());
    await expectLater(bytes.prepare(api,retry.single,Cancellation()),throwsA(isA<PlaybackFailure>().having((e)=>e.kind,'kind','RANGE_FAILED')));
    expect(api.calls.where((p)=>p=='share/sharepage/save').length,1);
    expect(api.calls.where((p)=>p=='archive/unarchive').length,1);
    bytes.close();
  });
  test(
      'saved real overnight directories retain positives and reject HDTS; archive parent remains eligible',
      () {
    final rows = jsonDecode(
            File('test/v2/fixtures/overnight_canaries.json').readAsStringSync())
        as List;
    final results = <Map<String, dynamic>>[];
    var recoveredArchive = false, captureRejected = 0;
    for (final row in rows) {
      final target =
          ContentItem.fromJson(Map<String, dynamic>.from(row['target']));
      final c = ShareCandidate(
          shareId: row['shareHash'],
          name: row['sourceTitle'],
          source: 'site8');
      final fs = [
        for (final f in row['files'])
          ShareFile(
              share: c,
              id: '${row['files'].indexOf(f)}',
              parentId: 'parent',
              name: f['filename'],
              path: f['path'],
              size: int.parse(f['bytes']),
              duration: double.parse(f['duration']),
              directory: f['directory'] == 'True')
      ];
      for (var i = 0; i < fs.length; i++) {
        final f = fs[i],
            old = row['files'][i],
            q = ContextQualifier.qualify(target, f, fs);
        results.add({
          'movie': target.title,
          'shareHash': c.shareId,
          'filename': f.name,
          'path': f.path,
          'before': old['confidence'],
          'after': q.confidence,
          'tier': q.tier,
          'identity': q.identity,
          'main': q.main,
          'reasons': q.reasons
        });
        if (old['confidence'] == 'CONFIRMED' &&
            !ReleaseSemantics.capture(f.path))
          expect(q.confirmed, true, reason: f.path);
        if (f.name.contains('HDTS')) {
          expect(q.confirmed, false);
          captureRejected++;
        }
        if (target.title == '欢迎来龙餐馆' && f.name.endsWith('.zip')) {
          expect(ArchiveRescue.eligible(target, f), true, reason: f.path);
          final p = ResourceProvenance(
              movieKey: target.key,
              movieYear: target.year,
              shareId: c.shareId,
              sourceTitle: c.name,
              movieParent: f.path.substring(0, f.path.lastIndexOf('/') + 1),
              originalArchiveFid: f.id,
              savedArchiveFid: 'saved',
              saveTaskId: 'save',
              unarchiveTaskId: 'extract',
              scopeFid: 'scope',
              generatedFid: 'generated');
          final extracted = ShareFile(
              share: c,
              id: 'main',
              parentId: 'generated',
              name: '龙餐.mkv',
              path: '/龙餐/龙餐.mkv',
              size: 3955274007,
              duration: 8404,
              accountOwned: true,
              provenance: p,
              ancestorFids: ['generated']);
          final inherited =
              ProvenanceQualification.qualify(target, extracted, [extracted]);
          expect(inherited.confirmed, true,
              reason: inherited.reasons.toString());
          recoveredArchive = true;
          results.add({
            'movie': target.title,
            'filename': extracted.name,
            'before': 'AMBIGUOUS',
            'after': inherited.confidence,
            'tier': inherited.tier,
            'reasons': inherited.reasons,
            'provenance': true
          });
        }
      }
    }
    expect(captureRejected, greaterThan(0));
    expect(recoveredArchive, true);
  });
}
