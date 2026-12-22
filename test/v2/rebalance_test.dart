import 'dart:convert';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fake_async/fake_async.dart';
import 'package:flauncher/models/content_item.dart';
import 'package:flauncher/playback/context_qualification.dart';
import 'package:flauncher/playback/candidate_qualification.dart';
import 'package:flauncher/playback/movie_session.dart';
import 'package:flauncher/playback/resource.dart';
import 'package:flauncher/playback/local_range_proxy.dart';
import 'package:flauncher/playback/frozen_movie_sources.dart';
import 'package:flauncher/playback/pansou.dart';
import 'package:flauncher/providers/movie_discovery_visibility.dart';
import 'support/v241_context.dart';
import 'support/v241_candidate.dart';
import 'recall_session_test.dart'
    show m, TestSources, TestQuark, TestBytes, MemoryStorage;

class SlowCache extends MemoryStorage {
  @override
  Future<Map<String, dynamic>?> read(String key) async {
    await Future<void>.delayed(const Duration(seconds: 6));
    return null;
  }
}

class ResilientSources extends TestSources {
  @override
  Future<List<ShareCandidate>> search(MovieSourceSpec s, ContentItem movie,
      Cancellation t, String owner) async {
    if (s.id == 'site1') throw const PlaybackFailure('RATE_LIMITED');
    if (s.id == 'site7' && !s.deep)
      return [ShareCandidate(shareId: 'fallback', name: m.title, source: s.id)];
    return [];
  }
}

class DualFiles extends TestQuark {
  @override
  Future<List<ShareFile>> inspectMovie(
          ShareCandidate c, Cancellation t, int Function(String) priority,
          {bool Function(List<ShareFile>)? stopWhen}) async =>
      [
        ShareFile(
            share: c,
            id: 'bad4k',
            parentId: '0',
            name: 'Dear.You.2026.2160p.WEB-DL.mkv',
            size: 23000000000,
            duration: 7116),
        ShareFile(
            share: c,
            id: 'good1080',
            parentId: '0',
            name: 'Dear.You.2026.1080p.WEB-DL.mkv',
            size: 10000000000,
            duration: 7116)
      ];
}

class FailFirstFile extends TestBytes {
  @override
  Future<void> verify(ResolvedMedia media, Cancellation t) async {
    calls++;
    t.check();
    if (media.file.id == 'bad4k') throw const PlaybackFailure('RANGE_FAILED');
  }
}

class LoginRequired extends TestBytes {
  @override
  Future<void> verify(ResolvedMedia media, Cancellation t) async {
    calls++;
    throw const PlaybackFailure('AUTH_REQUIRED');
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('paired real canary directory qualification with v2.41 golden',
      () async {
    await ContextQualifier.load();
    await V241Qualifier.load();
    final records =
        jsonDecode(File('test/v2/fixtures/v242_canary.json').readAsStringSync())
            as List;
    final results = <Map<String, dynamic>>[];
    for (final row in records) {
      final target =
          ContentItem.fromJson(Map<String, dynamic>.from(row['target']));
      final fs = [
        for (final f in row['files'])
          ShareFile(
              share: ShareCandidate(
                  shareId: row['shareHash'],
                  name: row['source'],
                  source: row['provider']),
              id: f['id'],
              parentId: f['parentId'],
              name: f['filename'],
              path: f['path'],
              size: f['size'],
              duration: (f['duration'] as num).toDouble(),
              directory: f['directory'])
      ];
      for (final f in fs.where((f) => f.isVideo)) {
        final old = V241Qualifier.qualify(target, f, fs),
            q = ContextQualifier.qualify(target, f, fs);
        final before = V241CandidateQualification.classify(target, f, fs, old),
            after = CandidateQualification.classify(target, f, fs, q);
        results.add({
          'target': target.title,
          'originalTitle': target.originalTitle,
          'year': target.year,
          'aliases': target.trustedAliases,
          'share': row['shareHash'],
          'provider': row['provider'],
          'sourceTitle': row['source'],
          'rawPath': f.path,
          'rawFilename': f.name,
          'normalizedPath': ContextQualifier.norm(f.path),
          'filesize': f.size,
          'duration': f.duration,
          'targetRuntime': target.runtimeMinutes,
          'oldScore': old.identity,
          'newScore': q.identity,
          'oldState': before.name,
          'newState': after.name,
          'tier': q.tier,
          'main': q.main,
          'reason': q.reasons
        });
        if (old.confirmed && after != CandidateDisposition.confirmed)
          expect(
              q.reasons.isNotEmpty ||
                  ContextQualifier.foreignTitleConflict(target, f),
              true,
              reason: 'downgrade must be explained: ${f.path}');
      }
    }
    File('../research/v242_rebalance/qualification_before_after.json')
        .writeAsStringSync(jsonEncode(results));
    final groupA = results
        .where((r) =>
            ['诺曼底72小时', '蜘蛛侠：崭新之日', '玩具总动员5', '我，许可'].contains(r['target']) &&
            r['oldState'] == 'suspected')
        .toList();
    expect(groupA.where((r) => r['newState'] == 'confirmed').length,
        greaterThanOrEqualTo(6));
  });
  test('short Chinese movie title preserves explicit source punctuation boundary', () async {
    await ContextQualifier.load();
    for (final label in ['八仙！ 点击打开 八仙！ 第1集', '八仙！ 前往下载', '电影：八仙！（2026）', '八仙! (2026) 1080P']) {
      expect(ContextQualifier.titleMatch('八仙！', label), true, reason: label);
    }
    for (final label in ['八仙全传', '八仙过海', '八仙 全传']) {
      expect(ContextQualifier.titleMatch('八仙！', label), false, reason: label);
    }
  });
  test('non-English aliases cannot reduce to incidental numeric release tags',
      () async {
    await ContextQualifier.load();
    expect(ContextQualifier.titleMatch('8 เซียน ขอให้จึ้ง!', '韩剧2026 1080P'),
        false);
    expect(ContextQualifier.titleMatch('007', '007.2026.mkv'), true);
    expect(ContextQualifier.titleMatch('F1', 'F1.2025.mkv'), true);
    expect(ContextQualifier.clean('It&#39;s OK'), "It's OK");
  });
  test(
      'explicit duration, different feature, year and series remain conflicting',
      () async {
    await ContextQualifier.load();
    final target = ContentItem.fromJson({...m.toJson(), 'runtimeMinutes': 118});
    for (final name in [
      'Other.Movie.2026.2160p.mkv',
      'Dear.You.2025.2160p.mkv',
      'Dear.You.S01E01.mkv',
      'sample.mkv'
    ]) {
      final f = ShareFile(
          share: ShareCandidate(shareId: 'bad', name: m.title),
          id: 'f',
          parentId: '0',
          name: name,
          path: '/${m.title} 2026/$name',
          size: 23000000000,
          duration: 7080);
      final q = ContextQualifier.qualify(target, f, [f]);
      expect(q.confirmed, false, reason: name);
      expect(CandidateQualification.classify(target, f, [f], q),
          name.startsWith('Other.Movie.') ? CandidateDisposition.suspected : CandidateDisposition.rejected);
    }
    final f = ShareFile(
        share: ShareCandidate(shareId: 'short', name: m.title),
        id: 'f',
        parentId: '0',
        name: 'Dear.You.2026.1080p.mkv',
        path: '/${m.title}/Dear.You.2026.1080p.mkv',
        size: 3000000000,
        duration: 3900);
    final q = ContextQualifier.qualify(target, f, [f]);
    expect(q.reasons, contains('INCOMPATIBLE_FEATURE_DURATION'));
    expect(CandidateQualification.classify(target, f, [f], q),
        CandidateDisposition.rejected);
  });
  test('pending cached revalidation prevents premature no-resource', () async {
    await ContextQualifier.load();
    fakeAsync((a) {
      final src = TestSources()..empty = true, bytes = TestBytes();
      final s = MovieSession(
          'cache-pending', m, TestQuark(), src, bytes, SlowCache());
      s.start();
      a.flushMicrotasks();
      a.elapse(const Duration(seconds: 3));
      a.flushMicrotasks();
      expect(s.discovering, true);
      expect(s.state, MovieResourceState.searching);
      a.elapse(const Duration(seconds: 4));
      a.flushMicrotasks();
      expect(s.state, MovieResourceState.noResource);
      s.dispose();
      src.close();
      bytes.close();
    });
  });
  test('independent delayed FAST source survives site1 rate limit',
      () async {
    await ContextQualifier.load();
    fakeAsync((a) {
      final src = ResilientSources(),
          q = TestQuark()..onlySuspected = false,
          bytes = TestBytes();
      final s = MovieSession('resilience', m, q, src, bytes, MemoryStorage());
      s.start();
      a.flushMicrotasks();
      a.elapse(const Duration(seconds: 4));
      a.flushMicrotasks();
      expect(s.resources, isNotEmpty);
      expect(s.defaultResource!.file.share.source, 'site7');
      expect(bytes.calls, greaterThan(0));
      s.dispose();
      src.close();
      bytes.close();
    });
  });
  test(
      'failed top-file media verification does not discard a valid same-share backup',
      () async {
    await ContextQualifier.load();
    fakeAsync((a) {
      final src = TestSources(), bytes = FailFirstFile();
      final session = MovieSession(
          'file-backup', m, DualFiles(), src, bytes, MemoryStorage());
      session.start();
      a.flushMicrotasks();
      a.elapse(const Duration(seconds: 4));
      a.flushMicrotasks();
      expect(session.defaultResource, isNotNull);
      expect(session.defaultResource!.file.id, 'good1080');
      expect(bytes.calls, greaterThan(1));
      session.dispose();
      src.close();
      bytes.close();
    });
  });
  test('backup isolation preserves authentication-required feedback', () async {
    await ContextQualifier.load();
    fakeAsync((a) {
      final src = TestSources(), bytes = LoginRequired();
      final session = MovieSession('auth-feedback', m, DualFiles(), src, bytes, MemoryStorage());
      session.start();
      a.flushMicrotasks();
      a.elapse(const Duration(seconds: 4));
      a.flushMicrotasks();
      expect(session.resources, isEmpty);
      expect(session.error, const PlaybackFailure('AUTH_REQUIRED').message);
      session.dispose();
      src.close();
      bytes.close();
    });
  });
  test(
      'Chinese discovery visibility preserves metadata and English Resolver aliases',
      () {
    ContentItem item(String id, String title,
            {List<String> aliases = const [], bool tv = false}) =>
        ContentItem(
            id: id,
            isTv: tv,
            title: title,
            overview: '',
            date: '2026',
            trustedAliases: aliases);
    final hidden = item('tmdb:movie:1', 'English Only'),
        zh = item('tmdb:movie:2', 'English Alternate', aliases: ['中文译名']),
        traditional = item('tmdb:movie:3', '繁體中文'),
        tv = item('tmdb:tv:4', 'English TV', tv: true),
        native = item('douban:5', 'English Douban');
    final kept =
        primaryMovieDiscoveryItems([hidden, zh, traditional, tv, native]);
    expect(kept.length, 4);
    expect(kept.first.title, '中文译名');
    expect(kept.first.trustedAliases, contains('English Alternate'));
    expect(zh.title, 'English Alternate');
    expect(hidden.key, 'tmdb:movie:1');
  });
}
