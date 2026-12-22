import 'resource_health.dart';
import 'dart:async';
import 'package:flutter/foundation.dart';
import '../models/content_item.dart';
import 'resource.dart';
import 'pansou.dart';
import 'search_provider.dart';
import 'quark_resolver.dart';
import 'discovery_storage.dart';
import 'movie_matcher.dart';
import 'search_trace.dart';

class MovieResolver extends ChangeNotifier {
  final SearchProviderChain pansou;
  final QuarkShareResolver quark;
  final ResourceDiscoveryStorage storage;
  final Duration discoveryTimeout, cacheHedge, cachedInspectionTimeout;
  final VoidCallback Function()? beginForeground;
  Cancellation? _cancel;
  bool loading = false, _disposed = false;
  String? error;
  List<ShareFile> resources = [];
  MovieResolver(this.pansou, this.quark, this.storage,
      {this.discoveryTimeout = const Duration(seconds: 45),
      this.beginForeground,
      this.cacheHedge = const Duration(milliseconds: 750),
      this.cachedInspectionTimeout = const Duration(seconds: 12)});
  Future<List<ShareFile>> find(ContentItem item, Cancellation token,
      {bool existenceOnly = false}) async {
    final inspection = Cancellation();
    var partial = <ShareFile>[];
    token.attach(inspection.cancel);
    try {
      final found = await _find(item, inspection,
              existenceOnly: existenceOnly,
              onUseful: (files) => partial = List.of(files))
          .timeout(discoveryTimeout, onTimeout: () {
        inspection.cancel();
        // A validated file must not be discarded merely because the optional
        // ranking window or another candidate reaches the overall deadline.
        if (partial.isNotEmpty) return partial;
        throw const PlaybackFailure('NETWORK_FAILED');
      });
      token.check();
      // Availability inspections already paid for real share/file discovery.
      // Reuse that stable parent hint on the poster; still revalidate it live.
      if (found.isNotEmpty) {
        await storage
            .write('movie-inspection:${item.key}', _evidence(found))
            .catchError((Object _) {});
      }
      token.check();
      return found;
    } finally {
      token.detach(inspection.cancel);
      inspection.cancel();
    }
  }

  Future<List<ShareFile>> _find(ContentItem item, Cancellation token,
      {bool existenceOnly = false,
      void Function(List<ShareFile>)? onUseful}) async {
    final files = <String, ShareFile>{};
    var networkFailed = false;
    final queries = MovieMatcher.queries(item);
    if (queries.isEmpty) return [];
    final group = queries;
    final query = group.first;
    SearchQuery request(String keyword) => SearchQuery(keyword,
        title: item.title,
        originalTitle: item.originalTitle,
        year: item.year,
        mediaType: 'movie');
    searchTrace('movieQuery',
        {'keyword': query, 'year': item.year, 'existenceOnly': existenceOnly});
    try {
      await pansou.collect(request(query),
          alternatives: group.skip(1).map(request).toList(),
          candidatePriority: (r) =>
              MovieMatcher.candidatePriority(item, r.title),
          cancellation: token,
          enough: existenceOnly ? 1 : 3,
          satisfied: () => files.length >= (existenceOnly ? 1 : 3),
          accept: (resource, inspection) async {
            var useful = false;
            await for (final batch
                in quark.videoBatches(resource.candidate, inspection)) {
              inspection.check();
              var matching = 0;
              for (final file in batch) {
                final matched = MovieMatcher.matches(item, file.name);
                searchTrace('movieFileMatch', {
                  'movieTitle': item.title,
                  'provider': resource.providerId,
                  'shareKey': searchShareKey(resource.candidate.shareId),
                  'fileName': file.name,
                  'matched': matched,
                  'hasOriginalTitle': item.originalTitle.isNotEmpty
                });
                if (!matched) continue;
                files[file.identity.id] = file;
                useful = true;
                matching++;
                if (existenceOnly) break;
              }
              searchTrace('movieFiles', {
                'movieTitle': item.title,
                'provider': resource.providerId,
                'shareKey': searchShareKey(resource.candidate.shareId),
                'videos': batch.length,
                'matched': matching,
                'totalMatched': files.length
              });
              if (useful) onUseful?.call(files.values.toList());
              // Keep variants from this page, then inspect other shares.
              if (useful) return true;
            }
            return useful;
          });
    } on PlaybackFailure catch (e) {
      token.check();
      if (e.kind != 'NETWORK_FAILED') rethrow;
      networkFailed = true;
    }
    if (files.isEmpty && networkFailed)
      throw const PlaybackFailure('NETWORK_FAILED');
    return files.values.toList();
  }

  /// A successful cache entry is a share/file hint, not a cached download URL.
  /// Race live revalidation against a hedged fresh search; errors cannot win.
  Future<List<ShareFile>> _discover(ContentItem item, Cancellation token,
      {String? preferredId, bool useCache = true}) async {
    if (!useCache) return find(item, token);
    final ready = Completer<List<ShareFile>>();
    final cached = Cancellation(), fresh = Cancellation();
    var cacheDone = false, freshDone = false, freshStarted = false;
    Object? searchError;
    Timer? hedge;
    void finish(List<ShareFile> files) {
      if (!ready.isCompleted) ready.complete(files);
    }

    void checkFinished() {
      if (cacheDone && freshDone && !ready.isCompleted) {
        if (searchError != null)
          ready.completeError(searchError!);
        else
          finish([]);
      }
    }

    void abort() {
      cached.cancel();
      fresh.cancel();
      hedge?.cancel();
      if (!ready.isCompleted)
        ready.completeError(const PlaybackFailure('CANCELLED'));
    }

    token.attach(abort);
    void startFresh() {
      if (ready.isCompleted || freshStarted) return;
      freshStarted = true;
      unawaited(find(item, fresh).then((files) {
        if (files.isNotEmpty) finish(files);
      }).catchError((Object e) {
        searchError = e;
      }).whenComplete(() {
        freshDone = true;
        checkFinished();
      }));
    }

    hedge = Timer(cacheHedge, startFresh);
    unawaited(_recheckCached(item, cached, preferredId: preferredId)
        .then((files) {
          if (files.isNotEmpty) finish(files);
        })
        .catchError((Object _) {})
        .whenComplete(() {
          cacheDone = true;
          if (!ready.isCompleted) {
            hedge?.cancel();
            startFresh();
          }
          checkFinished();
        }));
    try {
      return await ready.future;
    } finally {
      hedge.cancel();
      cached.cancel();
      fresh.cancel();
      token.detach(abort);
    }
  }

  Future<List<ShareFile>> _recheckCached(ContentItem item, Cancellation token,
      {String? preferredId}) async {
    final caches = await Future.wait([
      storage.read('movie:${item.key}'),
      storage.read('movie-inspection:${item.key}'),
    ]);
    token.check();
    final values = [
      for (final cache in caches)
        ...((cache?['resources'] as List?) ?? []).whereType<Map>()
    ];
    if (preferredId != null) {
      values.sort((a, b) => (b['resourceId'] == preferredId ? 1 : 0)
          .compareTo(a['resourceId'] == preferredId ? 1 : 0));
    }
    final candidates = <Map>[], seen = <String>{}, sources = <String>{};
    for (final value in values) {
      try {
        final share =
            ShareCandidate.fromJson(Map<String, dynamic>.from(value['share']));
        final id = '${value['resourceId']}';
        final penalty = await ResourceHealthStore(storage).penalty(id);
        token.check();
        if (penalty != 0 ||
            !seen.add('${share.checkKey}:${value['parentId']}') ||
            !sources.add(share.source)) continue;
        candidates.add(value);
        if (candidates.length == 2) break;
      } on PlaybackFailure {
        rethrow;
      } catch (_) {}
    }
    if (candidates.isEmpty) return [];
    final done = Completer<List<ShareFile>>();
    var remaining = candidates.length;
    void abort() {
      if (!done.isCompleted)
        done.completeError(const PlaybackFailure('CANCELLED'));
    }

    token.attach(abort);
    for (final value in candidates) {
      final check = Cancellation();
      token.attach(check.cancel);
      unawaited(() async {
        try {
          final share = ShareCandidate.fromJson(
              Map<String, dynamic>.from(value['share']));
          final files = await pansou.inspectCandidate(
              share.source,
              check,
              () => quark
                      .listShare(share,
                          parent: value['parentId'] ?? '0', cancellation: check)
                      .timeout(cachedInspectionTimeout, onTimeout: () {
                    check.cancel();
                    throw const PlaybackFailure('NETWORK_FAILED');
                  }));
          check.check();
          if (!files.any((f) =>
              f.identity.id == value['resourceId'] &&
              f.isVideo &&
              MovieMatcher.matches(item, f.name))) return;
          final valid = files
              .where((f) => f.isVideo && MovieMatcher.matches(item, f.name))
              .toList();
          if (!done.isCompleted) {
            searchTrace('movieCacheReady', {
              'title': item.title,
              'files': valid.length,
              'preferred': value['resourceId'] == preferredId
            });
            done.complete(valid);
          }
        } catch (_) {
          // Stale cache / slow inspection cannot gate the parallel fresh chain.
        } finally {
          token.detach(check.cancel);
          check.cancel();
          remaining--;
          if (remaining == 0 && !done.isCompleted) done.complete([]);
        }
      }());
    }
    try {
      return await done.future;
    } finally {
      token.detach(abort);
    }
  }

  Future<void> resolve(ContentItem item,
      {String? preferredId, bool useCache = true}) async {
    final elapsed = Stopwatch()..start();
    final releaseForeground = beginForeground?.call();
    _cancel?.cancel();
    final token = Cancellation();
    _cancel = token;
    loading = true;
    error = null;
    resources = [];
    notifyListeners();
    try {
      final found = await _discover(item, token,
          preferredId: preferredId, useCache: useCache);
      token.check();
      if (_disposed || !identical(_cancel, token)) return;
      final health = ResourceHealthStore(storage),
          penalties = <String, double>{};
      for (final file in found) {
        penalties[file.identity.id] = await health.penalty(file.identity.id);
        token.check();
      }
      resources = List.of(found)
        ..sort((a, b) => (ResourceRanker.score(b,
                    durationSeconds: item.runtimeMinutes == null
                        ? null
                        : item.runtimeMinutes! * 60) -
                (penalties[b.identity.id] ?? 0))
            .compareTo(ResourceRanker.score(a,
                    durationSeconds: item.runtimeMinutes == null
                        ? null
                        : item.runtimeMinutes! * 60) -
                (penalties[a.identity.id] ?? 0)));
      final index = resources.indexWhere((f) =>
          f.identity.id == preferredId && (penalties[f.identity.id] ?? 0) == 0);
      if (index > 0) resources.insert(0, resources.removeAt(index));
      if (resources.isEmpty) error = const PlaybackFailure('NO_MATCH').message;
      // Persist stable evidence only, never short-lived download links.
      if (resources.isNotEmpty)
        await storage.write('movie:${item.key}', _evidence(resources));
    } catch (e) {
      if (!token.cancelled && !_disposed && identical(_cancel, token))
        error = e is PlaybackFailure
            ? e.message
            : const PlaybackFailure('RESOLVE_FAILED').message;
    } finally {
      releaseForeground?.call();
      if (!_disposed && identical(_cancel, token)) {
        loading = false;
        searchTrace('movieResolveReady', {
          'title': item.title,
          'files': resources.length,
          'error': error,
          'elapsedMs': elapsed.elapsedMilliseconds,
          'useCache': useCache
        });
        notifyListeners();
      }
    }
  }

  void cancel() {
    _cancel?.cancel();
  }

  Map<String, dynamic> _evidence(List<ShareFile> files) => {
        'checkedAt': DateTime.now().toIso8601String(),
        'resources': files
            .map((f) => {
                  'resourceId': f.identity.id,
                  'share': f.share.toJson(),
                  'fileId': f.id,
                  'parentId': f.parentId,
                  'name': f.name,
                  'size': f.size,
                })
            .toList(),
      };

  @override
  void dispose() {
    _disposed = true;
    cancel();
    super.dispose();
  }
}
