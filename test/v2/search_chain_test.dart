import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:flauncher/playback/search_provider.dart';
import 'package:flauncher/playback/pansou.dart';
import 'package:flauncher/playback/resource.dart';
import 'package:flauncher/playback/discovery_storage.dart';
import '../support/wait.dart';

class FakeProvider implements SearchProvider {
  @override
  final String id;
  final List<SearchResource>? results;
  int calls = 0;
  FakeProvider(this.id, this.results);
  @override
  Future<List<SearchResource>> search(SearchQuery q,
      {Cancellation? cancellation}) async {
    calls++;
    if (results == null) throw const PlaybackFailure('NETWORK_FAILED');
    return results!;
  }
}

SearchResource resource(String id, {String password = ''}) => SearchResource(
    title: id,
    shareUrl: Uri.parse('https://pan.quark.cn/s/$id?tracking=1'),
    providerId: 'fake',
    password: password);

class DelayedProvider implements SearchProvider {
  @override
  final String id;
  final Duration delay;
  Cancellation? active;
  int calls = 0;
  DelayedProvider(this.id, this.delay);
  @override
  Future<List<SearchResource>> search(SearchQuery q,
      {Cancellation? cancellation}) async {
    calls++;
    active = cancellation;
    final result = Completer<List<SearchResource>>();
    final timer = Timer(delay, () => result.complete([resource(id)]));
    void abort() {
      timer.cancel();
      if (!result.isCompleted)
        result.completeError(const PlaybackFailure('CANCELLED'));
    }

    cancellation?.attach(abort);
    try {
      return await result.future;
    } finally {
      cancellation?.detach(abort);
    }
  }
}

void main() {
  test('plain candidate search cannot create positive Quark inspection evidence', () async {
    final dir = await Directory.systemTemp.createTemp('raw-search-evidence-');
    final storage = ResourceDiscoveryStorage(directory: () async => dir);
    try {
      final chain = SearchProviderChain([FakeProvider('source', [resource('raw')])], storage: storage);
      expect(await chain.search(const SearchQuery('film')), hasLength(1));
      expect(await storage.read('share-check:${resource('raw').candidate.checkKey}'), isNull);
      await storage.read('search:source:film');
    } finally { await deleteWhenReleased(dir); }
  });

  test(
      'cached candidates are inspected before a healthy but slow provider finishes',
      () async {
    final dir = await Directory.systemTemp.createTemp('cache-first-search-');
    final storage = ResourceDiscoveryStorage(directory: () async => dir);
    final source = DelayedProvider('slow', const Duration(seconds: 1));
    try {
      await storage.write('search:slow:film', {
        'resources': [resource('cached-valid').candidate.toJson()]
      });
      final chain = SearchProviderChain([source], storage: storage);
      final result = await chain.collect(const SearchQuery('film'),
          enough: 1,
          accept: (r, _) async => r.candidate.shareId == 'cached-valid');
      expect(result.single.candidate.shareId, 'cached-valid');
      expect(source.active!.cancelled, true);
      // Successful cache reuse neither waits for nor invents network success.
      expect(chain.health['slow']!.lastSuccessAt, isNull);
    } finally {
      await deleteWhenReleased(dir);
    }
  });

  test(
      'title priority changes order without rejecting vague collection candidates',
      () async {
    final inspected = <String>[];
    final chain = SearchProviderChain([
      FakeProvider('source', [
        for (var i = 0; i < 20; i++) resource('collection$i'),
        resource('target'),
      ])
    ]);
    final result = await chain.collect(const SearchQuery('film'),
        enough: 2,
        candidatePriority: (r) => r.title == 'target' ? 100 : 0,
        accept: (r, _) async {
          inspected.add(r.candidate.shareId);
          return r.title == 'target' || r.title == 'collection0';
        });
    expect(inspected.first, 'target');
    expect(result.map((r) => r.candidate.shareId),
        containsAll(['target', 'collection0']));
  });

  test(
      'aliases share source quotas and deduplication instead of multiplying inspections',
      () async {
    final pending = Completer<bool>(), inspected = <String>{};
    final perSource = <String, int>{}, peaks = <String, int>{};
    var running = 0, peak = 0;
    final providers = [
      for (final source in ['a', 'b', 'c'])
        FakeProvider(
            source, [for (var i = 0; i < 4; i++) resource('$source$i')])
    ];
    final chain = SearchProviderChain(providers,
        stagger: const Duration(milliseconds: 5),
        queryStagger: const Duration(milliseconds: 1));
    final result = chain.collect(const SearchQuery('中文'),
        alternatives: const [SearchQuery('English')],
        enough: 1, accept: (r, token) async {
      final source = r.candidate.shareId.substring(0, 1);
      expect(inspected.add(r.candidate.shareId), true);
      running++;
      perSource[source] = (perSource[source] ?? 0) + 1;
      if (running > peak) peak = running;
      if (perSource[source]! > (peaks[source] ?? 0))
        peaks[source] = perSource[source]!;
      try {
        if (source == 'c') return true;
        final useful = await pending.future;
        token.check();
        return useful;
      } finally {
        running--;
        perSource[source] = perSource[source]! - 1;
      }
    });
    expect((await result).single.candidate.shareId, startsWith('c'));
    expect(peak, lessThanOrEqualTo(6));
    expect(peaks.values.every((v) => v <= 2), true);
    pending.complete(false);
    await Future<void>.delayed(Duration.zero);
  });

  test('recent positive checks prioritize but never bypass live validation',
      () async {
    final dir = await Directory.systemTemp.createTemp('positive-order-');
    final storage = ResourceDiscoveryStorage(directory: () async => dir);
    final checked = <String>[];
    try {
      await storage.write(
          'share-check:${resource('previous-valid').candidate.checkKey}',
          {'state': 'ok', 'checkedAt': DateTime.now().toIso8601String()});
      final chain = SearchProviderChain([
        FakeProvider('source', [
          resource('unknown'),
          resource('previous-valid'),
          resource('new-valid')
        ])
      ], storage: storage);
      final result = await chain.collect(const SearchQuery('film'), enough: 1,
          accept: (r, _) async {
        checked.add(r.candidate.shareId);
        if (r.title == 'previous-valid')
          throw const PlaybackFailure('LINK_BAD');
        return r.title == 'new-valid';
      });
      expect(checked.first, 'previous-valid');
      expect(result.single.title, 'new-valid');
      expect(
          (await storage.read(
                  'share-check:${resource('previous-valid').candidate.checkKey}'))![
              'state'],
          'bad');
      await storage.read('search:source:film');
    } finally {
      await deleteWhenReleased(dir);
    }
  });

  test(
      'definitively expired shares are cached separately; network errors are retried',
      () async {
    final dir = await Directory.systemTemp.createTemp('share-check-');
    final storage = ResourceDiscoveryStorage(directory: () async => dir);
    try {
      final chain = SearchProviderChain([
        FakeProvider('source',
            [resource('expired'), resource('transient'), resource('valid')])
      ], storage: storage);
      final checks = <String>[];
      Future<bool> accept(SearchResource r, Cancellation _) async {
        final id = r.candidate.shareId;
        checks.add(id);
        if (id == 'expired') throw const PlaybackFailure('LINK_BAD');
        if (id == 'transient') throw const PlaybackFailure('NETWORK_FAILED');
        return true;
      }

      await chain.collect(const SearchQuery('film'), enough: 1, accept: accept);
      expect(
          (await storage.read(
                  'share-check:${resource('expired').candidate.checkKey}'))![
              'state'],
          'bad');
      checks.clear();
      await chain.collect(const SearchQuery('film'), enough: 1, accept: accept);
      expect(checks, containsAll(['transient', 'valid']));
      expect(checks, isNot(contains('expired')));
      // Candidate persistence intentionally does not block search completion.
      // Drain that independent write before removing the Windows fixture.
      await storage.read('search:source:film');
    } finally {
      await deleteWhenReleased(dir);
    }
  });
  test('late fallback gets a full inspection budget while first provider hangs',
      () async {
    final first = DelayedProvider('hung', const Duration(seconds: 1));
    final fallback =
        DelayedProvider('fallback', const Duration(milliseconds: 40));
    final chain = SearchProviderChain([first, fallback],
        stagger: const Duration(milliseconds: 20),
        searchTimeout: const Duration(milliseconds: 100),
        collectionTimeout: const Duration(milliseconds: 100),
        inspectionTimeout: const Duration(milliseconds: 120));
    final result = await chain.collect(const SearchQuery('Interstellar'),
        enough: 1, accept: (r, token) async {
      await Future<void>.delayed(const Duration(milliseconds: 80));
      token.check();
      return true;
    });
    expect(result.single.candidate.shareId, 'fallback');
    expect(first.active!.cancelled, true);
    // Closing admission can cancel this source before its own timeout fires;
    // either ordering must preserve the late inspection and release the source.
    expect(chain.health['hung']!.consecutiveFailures, lessThanOrEqualTo(1));
  });
  test('one useful candidate proceeds while other inspections remain pending',
      () async {
    final pending = Completer<bool>();
    final tokens = <Cancellation>[];
    final chain = SearchProviderChain([
      FakeProvider(
          'source', [resource('usable'), resource('slow1'), resource('slow2')])
    ],
        settleAfterFirst: const Duration(milliseconds: 20),
        collectionTimeout: const Duration(milliseconds: 200),
        inspectionTimeout: const Duration(milliseconds: 150));
    final result = await chain.collect(const SearchQuery('movie'), enough: 3,
        accept: (r, token) async {
      if (r.candidate.shareId == 'usable') return true;
      tokens.add(token);
      return pending.future;
    });
    expect(result.single.candidate.shareId, 'usable');
    expect(pending.isCompleted, false);
    expect(tokens.every((token) => token.cancelled), true);
    pending.complete(false);
  });
  test(
      'collection deadline cancels a hung inspection and reports retryable failure',
      () async {
    final pending = Completer<bool>();
    Cancellation? active;
    final chain = SearchProviderChain([
      FakeProvider('source', [resource('slow')])
    ],
        collectionTimeout: const Duration(milliseconds: 20),
        inspectionTimeout: const Duration(milliseconds: 100));
    await expectLater(
        chain.collect(const SearchQuery('movie'), accept: (_, token) {
          active = token;
          return pending.future;
        }),
        throwsA(isA<PlaybackFailure>()
            .having((e) => e.kind, 'kind', 'NETWORK_FAILED')));
    expect(active!.cancelled, true);
    pending.complete(false);
  });
  test(
      'staggered second source delivers before slow first and cancels unneeded work',
      () async {
    final first = DelayedProvider('slow', const Duration(seconds: 1));
    final second = FakeProvider('fast', [resource('valid')]);
    final third = FakeProvider('unused', [resource('unused')]);
    final chain = SearchProviderChain([first, second, third],
        stagger: const Duration(milliseconds: 20));
    final result = await chain.collect(const SearchQuery('movie'),
        enough: 1, accept: (_, __) async => true);
    expect(result.single.candidate.shareId, 'valid');
    expect(first.active!.cancelled, true);
    expect(second.calls, 1);
    expect(third.calls, 0);
  });
  test(
      'slow Quark inspection does not prevent third provider pipeline from delivering',
      () async {
    final first =
        FakeProvider('first', List.generate(4, (i) => resource('slow$i')));
    final second = FakeProvider('second', [resource('invalid')]);
    final third = FakeProvider('third', [resource('valid')]);
    final pending = Completer<bool>();
    Cancellation? inspection;
    final chain = SearchProviderChain([first, second, third],
        stagger: const Duration(milliseconds: 20));
    final result = await chain.collect(const SearchQuery('movie'), enough: 1,
        accept: (r, token) async {
      if (r.candidate.shareId.startsWith('slow')) {
        inspection = token;
        return pending.future;
      }
      return r.candidate.shareId == 'valid';
    });
    expect(result.single.candidate.shareId, 'valid');
    expect(pending.isCompleted, false);
    expect(inspection!.cancelled, true);
    pending.complete(true);
    await Future<void>.delayed(Duration.zero);
    expect(result.length,
        1); // late successful inspection cannot alter delivered results
  });
  test('caller cancellation completes promptly and closes each active source',
      () async {
    final source = DelayedProvider('slow', const Duration(seconds: 1));
    final token = Cancellation();
    final chain = SearchProviderChain([source]);
    final result = chain.collect(const SearchQuery('movie'),
        cancellation: token, accept: (_, __) async => true);
    token.cancel();
    await expectLater(
        result,
        throwsA(
            isA<PlaybackFailure>().having((e) => e.kind, 'kind', 'CANCELLED')));
    expect(source.active == null || source.active!.cancelled, true);
  });
  test(
      'invalid candidates and provider outage continue until actual valid resources',
      () async {
    final a = FakeProvider('a', [resource('invalid')]),
        b = FakeProvider('b', null),
        c = FakeProvider('c', [resource('valid')]),
        d = FakeProvider('d', [resource('unused')]);
    final chain = SearchProviderChain([a, b, c, d]);
    final result = await chain.collect(const SearchQuery('movie'),
        enough: 1, accept: (r, _) async => r.candidate.shareId == 'valid');
    expect(result.single.candidate.shareId, 'valid');
    expect(d.calls, 0);
    expect(chain.health['b']!.consecutiveFailures, 1);
    await chain.collect(const SearchQuery('movie'),
        enough: 1, accept: (r, _) async => r.candidate.shareId == 'valid');
    expect(b.calls, 2); // failure never permanently disables the endpoint
  });
  test(
      'canonical shares deduplicate before inspection while upgraded code is retried',
      () async {
    final chain = SearchProviderChain([
      FakeProvider('a', [resource('x'), resource('x')]),
      FakeProvider('b',
          [resource('x', password: '1234'), resource('x', password: '1234')])
    ]);
    final inspected = <String>[];
    final result = await chain.collect(const SearchQuery('movie'), enough: 1,
        accept: (r, _) async {
      inspected.add(r.password);
      return r.password.isNotEmpty;
    });
    expect(inspected, ['', '1234']);
    expect(result.single.password, '1234');
  });
  test(
      'outage preserves successful cached candidates and cannot overwrite them',
      () async {
    final dir = await Directory.systemTemp.createTemp('search-cache-');
    final storage = ResourceDiscoveryStorage(directory: () async => dir);
    try {
      await SearchProviderChain([
        FakeProvider('a', [resource('saved')])
      ], storage: storage)
          .collect(const SearchQuery('movie'), accept: (_, __) async => true);
      final failed =
          SearchProviderChain([FakeProvider('a', null)], storage: storage);
      final result = await failed.collect(const SearchQuery('movie'),
          accept: (_, __) async => true);
      expect(result.single.candidate.shareId, 'saved');
      expect((await storage.read('search:a:movie'))!['resources'], isNotEmpty);
      await expectLater(
          SearchProviderChain([FakeProvider('b', null)]).collect(
              const SearchQuery('movie'),
              accept: (_, __) async => true),
          throwsA(isA<PlaybackFailure>()));
    } finally {
      await deleteWhenReleased(dir);
    }
  });
  test('PanSou uses proven POST merge body and accepts nested data envelope',
      () async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((req) async {
      expect(req.method, 'POST');
      expect(req.uri.path, '/api/search');
      expect(jsonDecode(await utf8.decoder.bind(req).join()), {
        'kw': 'Interstellar',
        'cloud_types': ['quark'],
        'res': 'merge',
        'src': 'all'
      });
      req.response.headers.contentType = ContentType.json;
      req.response.write(jsonEncode({
        'code': 0,
        'data': {
          'merged_by_type': {
            'quark': [
              {'url': 'https://pan.quark.cn/s/abc?pwd=1234', 'note': 'film'}
            ]
          }
        }
      }));
      await req.response.close();
    });
    try {
      final results = await PanSouClient(
              endpoint: Uri.parse('http://127.0.0.1:${server.port}'))
          .search(const SearchQuery('Interstellar'));
      expect(results.single.password, '1234');
      expect(results.single.title, 'film');
    } finally {
      await server.close(force: true);
    }
  });
  test('sources persist toggles, edits, priority, additions and reset defaults',
      () async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    expect(SearchSource.load(prefs), isEmpty);
    const first = SearchSource('one', 'One', 'https://one.test');
    final values = [
      first.copy(enabled: false, baseUrl: 'https://replacement.test'),
      first,
      const SearchSource('custom', 'Custom', 'https://custom.test')
    ];
    await prefs.setString('search.sources.v2',
        jsonEncode(values.map((s) => s.toJson()).toList()));
    final restored = SearchSource.load(prefs);
    expect(restored.first.enabled, false);
    expect(restored.first.baseUrl, 'https://replacement.test');
    expect(restored.last.builtIn, false);
  });
}
