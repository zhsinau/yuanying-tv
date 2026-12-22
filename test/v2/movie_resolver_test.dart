import 'dart:io';
import 'dart:async';
import 'package:flutter_test/flutter_test.dart';
import 'package:flauncher/models/content_item.dart';
import 'package:flauncher/playback/movie_resolver.dart';
import 'package:flauncher/playback/quark_resolver.dart';
import 'package:flauncher/playback/search_provider.dart';
import 'package:flauncher/playback/pansou.dart';
import 'package:flauncher/playback/resource.dart';
import 'package:flauncher/playback/discovery_storage.dart';

const movie = ContentItem(
    id: 'tmdb:movie:157336',
    isTv: false,
    title: '星际穿越',
    originalTitle: 'Interstellar',
    overview: '',
    date: '2014-11-12',
    providerIds: {'tmdb': '157336'});

class Source implements SearchProvider {
  @override
  final String id;
  int calls = 0;
  Source(this.id);
  @override
  Future<List<SearchResource>> search(SearchQuery q,
      {Cancellation? cancellation}) async {
    calls++;
    return [
      SearchResource(
          title: 'candidate',
          shareUrl: Uri.parse('https://pan.quark.cn/s/$id'),
          providerId: id)
    ];
  }
}

class Inspector extends QuarkShareResolver {
  final inspected = <String>[];
  bool networkFailed = false;
  ShareFile file(ShareCandidate s) => ShareFile(
      share: s,
      id: 'film',
      parentId: 'folder',
      name: 'Interstellar.2014.2160p.mkv',
      size: 1024);
  @override
  Stream<List<ShareFile>> videoBatches(
      ShareCandidate s, Cancellation c) async* {
    inspected.add(s.shareId);
    if (networkFailed) throw const PlaybackFailure('NETWORK_FAILED');
    if (s.shareId != 'invalid') yield [file(s)];
  }

  @override
  Future<List<ShareFile>> listShare(ShareCandidate s,
      {String parent = '0', Cancellation? cancellation}) async {
    expect(parent, 'folder');
    inspected.add(s.shareId);
    if (networkFailed) throw const PlaybackFailure('NETWORK_FAILED');
    return [file(s)];
  }
}

class BlockingInspector extends Inspector {
  final pending = Completer<List<ShareFile>>();
  Cancellation? active;
  @override
  Stream<List<ShareFile>> videoBatches(
      ShareCandidate s, Cancellation c) async* {
    active = c;
    yield await pending.future;
  }
}

class SlowCachedInspector extends Inspector {
  final cached = Completer<List<ShareFile>>();
  Cancellation? cacheToken;
  @override
  Future<List<ShareFile>> listShare(ShareCandidate s,
      {String parent = '0', Cancellation? cancellation}) {
    cacheToken = cancellation;
    return cached.future;
  }
}

class AliasSource implements SearchProvider {
  @override
  String get id => 'alias-source';
  final queries = <String>[], primary = Completer<List<SearchResource>>();
  Cancellation? primaryToken;
  @override
  Future<List<SearchResource>> search(SearchQuery q,
      {Cancellation? cancellation}) async {
    queries.add(q.keyword);
    if (q.keyword == movie.title) {
      primaryToken = cancellation;
      return primary.future;
    }
    return [
      SearchResource(
          title: 'Interstellar.2014',
          shareUrl: Uri.parse('https://pan.quark.cn/s/valid'),
          providerId: id)
    ];
  }
}

Future<void> seedMovie(
    ResourceDiscoveryStorage storage, Inspector inspector) async {
  final file =
      inspector.file(const ShareCandidate(shareId: 'cached', name: 'film'));
  await storage.write('movie:${movie.key}', {
    'resources': [
      {
        'resourceId': file.identity.id,
        'share': file.share.toJson(),
        'fileId': file.id,
        'parentId': file.parentId,
        'name': file.name,
        'size': file.size,
      }
    ]
  });
}

void main() {
  test(
      'availability discovery leaves a stable parent hint for the poster fast path',
      () async {
    final dir =
        await Directory.systemTemp.createTemp('availability-poster-hint-');
    final storage = ResourceDiscoveryStorage(directory: () async => dir);
    final source = Source('valid'), inspector = Inspector();
    final resolver =
        MovieResolver(SearchProviderChain([source]), inspector, storage);
    try {
      expect(await resolver.find(movie, Cancellation(), existenceOnly: true),
          hasLength(1));
      final calls = source.calls;
      final evidence = await storage.read('movie-inspection:${movie.key}');
      expect(evidence.toString(), isNot(contains('download_url')));
      await resolver.resolve(movie);
      expect(source.calls, calls);
      expect(inspector.inspected, ['valid', 'valid']);
      expect(resolver.resources.single.identity.id, 'quark:valid:film');
    } finally {
      resolver.dispose();
      await dir.delete(recursive: true);
    }
  });

  test(
      'a verified file survives the overall deadline during the optional ranking window',
      () async {
    final dir =
        await Directory.systemTemp.createTemp('movie-partial-deadline-');
    final inspector = Inspector();
    final resolver = MovieResolver(
        SearchProviderChain([Source('valid')],
            settleAfterFirst: const Duration(seconds: 1)),
        inspector,
        ResourceDiscoveryStorage(directory: () async => dir),
        discoveryTimeout: const Duration(milliseconds: 100));
    try {
      await resolver.resolve(movie, useCache: false);
      expect(resolver.error, isNull);
      expect(resolver.resources.single.identity.id, 'quark:valid:film');
    } finally {
      resolver.dispose();
      await dir.delete(recursive: true);
    }
  });

  test(
      'poster reuse validates its cached folder without requiring watch history or fresh search',
      () async {
    final dir = await Directory.systemTemp.createTemp('poster-cache-');
    final storage = ResourceDiscoveryStorage(directory: () async => dir);
    final source = Source('valid'), inspector = Inspector();
    final resolver =
        MovieResolver(SearchProviderChain([source]), inspector, storage);
    try {
      await seedMovie(storage, inspector);
      await resolver.resolve(movie);
      expect(source.calls, 0);
      expect(resolver.resources.single.identity.id, 'quark:cached:film');
      expect(inspector.inspected, ['cached']);
      await resolver.resolve(movie, useCache: false);
      expect(source.calls,
          greaterThan(0)); // Change-resource really refreshes choices.
    } finally {
      resolver.dispose();
      await dir.delete(recursive: true);
    }
  });

  test(
      'slow cached folder cannot hold up a valid fresh result and is cancelled after the race',
      () async {
    final dir = await Directory.systemTemp.createTemp('poster-cache-hedge-');
    final storage = ResourceDiscoveryStorage(directory: () async => dir);
    final source = Source('valid'), inspector = SlowCachedInspector();
    final resolver = MovieResolver(
        SearchProviderChain([source],
            settleAfterFirst: const Duration(milliseconds: 10)),
        inspector,
        storage,
        cacheHedge: const Duration(milliseconds: 20));
    try {
      await seedMovie(storage, inspector);
      await resolver.resolve(movie);
      expect(inspector.cached.isCompleted, false);
      expect(inspector.cacheToken!.cancelled, true);
      expect(resolver.resources.single.identity.id, 'quark:valid:film');
      inspector.cached.complete([
        inspector.file(const ShareCandidate(shareId: 'cached', name: 'film'))
      ]);
      await Future<void>.delayed(Duration.zero);
      expect(resolver.resources.single.identity.id, 'quark:valid:film');
    } finally {
      resolver.dispose();
      await dir.delete(recursive: true);
    }
  });

  test(
      'original title can find a strictly matched movie while Chinese search is still pending',
      () async {
    final dir = await Directory.systemTemp.createTemp('movie-alias-');
    final source = AliasSource(), inspector = Inspector();
    final resolver = MovieResolver(
        SearchProviderChain([source],
            queryStagger: const Duration(milliseconds: 20),
            settleAfterFirst: const Duration(milliseconds: 10)),
        inspector,
        ResourceDiscoveryStorage(directory: () async => dir));
    try {
      await resolver.resolve(movie, useCache: false);
      expect(source.queries, [movie.title, movie.originalTitle]);
      expect(source.primary.isCompleted, false);
      expect(source.primaryToken!.cancelled, true);
      expect(resolver.resources.single.name, 'Interstellar.2014.2160p.mkv');
      source.primary.complete([]);
    } finally {
      resolver.dispose();
      await dir.delete(recursive: true);
    }
  });

  test(
      'whole movie search expires, cancels inspection and reports a retryable error',
      () async {
    final dir = await Directory.systemTemp.createTemp('movie-deadline-');
    final inspector = BlockingInspector();
    final resolver = MovieResolver(SearchProviderChain([Source('valid')]),
        inspector, ResourceDiscoveryStorage(directory: () async => dir),
        discoveryTimeout: const Duration(milliseconds: 20));
    try {
      await resolver.resolve(movie);
      expect(inspector.active!.cancelled, true);
      expect(resolver.loading, false);
      expect(resolver.error, const PlaybackFailure('NETWORK_FAILED').message);
      expect(resolver.resources, isEmpty);
      inspector.pending.complete([
        inspector.file(const ShareCandidate(shareId: 'valid', name: 'film'))
      ]);
      await Future<void>.delayed(Duration.zero);
      expect(resolver.resources, isEmpty);
    } finally {
      resolver.dispose();
      await dir.delete(recursive: true);
    }
  });
  test('real Resolver continues after candidate share contains no video',
      () async {
    final dir = await Directory.systemTemp.createTemp('movie-resolver-');
    final a = Source('invalid'), b = Source('valid'), inspector = Inspector();
    final resolver = MovieResolver(SearchProviderChain([a, b]), inspector,
        ResourceDiscoveryStorage(directory: () async => dir));
    try {
      await resolver.resolve(movie);
      expect(resolver.resources.single.identity.id, 'quark:valid:film');
      expect(inspector.inspected, ['invalid', 'valid']);
      expect(resolver.error, isNull);
    } finally {
      resolver.dispose();
      await dir.delete(recursive: true);
    }
  });
  test(
      'last successful identity re-inspects its saved folder before searching and outage retains evidence',
      () async {
    final dir = await Directory.systemTemp.createTemp('movie-preferred-');
    final source = Source('valid'), inspector = Inspector();
    final storage = ResourceDiscoveryStorage(directory: () async => dir);
    final resolver =
        MovieResolver(SearchProviderChain([source]), inspector, storage);
    try {
      await resolver.resolve(movie);
      final id = resolver.resources.single.identity.id;
      await resolver.resolve(movie, preferredId: id);
      expect(source.calls, 1);
      expect(inspector.inspected, ['valid', 'valid']);
      final saved = await storage.read('movie:${movie.key}');
      expect(saved.toString(), isNot(contains('download_url')));
      inspector.networkFailed = true;
      await resolver.resolve(movie);
      expect(resolver.error, isNotNull);
      expect((await storage.read('movie:${movie.key}'))!['resources'],
          saved!['resources']);
    } finally {
      resolver.dispose();
      await dir.delete(recursive: true);
    }
  });
}
