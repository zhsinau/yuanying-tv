part of 'search_provider.dart';

class _SearchTask {
  final int source;
  final SearchQuery query;
  const _SearchTask(this.source, this.query);
}

class _InspectionTask {
  final int source, sequence;
  final SearchQuery query;
  final SearchResource resource;
  final double priority;
  final bool cached;
  const _InspectionTask(this.source, this.sequence, this.query, this.resource,
      this.priority, this.cached);
}

/// Cached and fresh candidates enter one bounded, fair inspection queue.
/// Aliases share that queue and deduplication; they cannot multiply Quark load.
extension _SearchCollection on SearchProviderChain {
  Future<List<SearchResource>> _collect(SearchQuery query,
      {required Future<bool> Function(SearchResource, Cancellation) accept,
      bool Function()? satisfied,
      int enough = 3,
      bool exhaustive = false,
      bool liveOnly = false,
      Duration? discoveryTimeout,
      void Function(SearchResource)? onDiscovered,
      void Function(SearchResource, String)? onInspection,
      void Function(SearchResource)? onAccepted,
      Cancellation? cancellation,
      List<SearchQuery> alternatives = const [],
      double Function(SearchResource)? candidatePriority,
      bool rememberInspection = true}) async {
    cancellation?.check();
    final elapsed = Stopwatch()..start();
    final queries = <SearchQuery>[query];
    for (final alternative in alternatives.take(2)) {
      if (!queries.any((q) => q.keyword == alternative.keyword)) {
        queries.add(alternative);
      }
    }
    final tasks = [
      for (final q in queries)
        for (var source = 0; source < providers.length; source++)
          _SearchTask(source, q)
    ];
    searchTrace('chainStart', {
      'keyword': query.keyword,
      'providers': providers.map((p) => p.id).join(','),
      'aliases': queries.length,
      'enough': enough
    });
    final done = Completer<List<SearchResource>>();
    final accepted = <SearchResource>[], seen = <String, String>{};
    final pending = <_InspectionTask>[];
    final inspecting = Cancellation(), searches = <Cancellation>[];
    final timers = <Timer>[];
    final started = <int>{};
    final runningBySource = List.filled(providers.length, 0);
    final admittedBySource = List.filled(providers.length,0);
    var running = 0, activeSearches = 0, cacheReads = 0, sequence = 0;
    var completed = false, failed = false, admissionClosed = false;
    Timer? settleTimer;

    void finish([PlaybackFailure? error]) {
      if (done.isCompleted) return;
      searchTrace('chainFinish', {
        'keyword': query.keyword,
        'accepted': accepted.length,
        'deduplicated': seen.length,
        'error': error?.kind,
        'elapsedMs': elapsed.elapsedMilliseconds
      });
      if (error == null) {
        done.complete(List.of(accepted));
      } else {
        done.completeError(error);
      }
      for (final timer in timers) {
        timer.cancel();
      }
      pending.clear();
      inspecting.cancel();
      for (final token in searches) {
        token.cancel();
      }
    }

    void abort() => finish(const PlaybackFailure('CANCELLED'));
    cancellation?.attach(abort);
    void completeIfFinished() {
      if (running == 0 &&
          pending.isEmpty &&
          activeSearches == 0 &&
          cacheReads == 0 &&
          (admissionClosed || started.length == tasks.length)) {
        finish(accepted.isEmpty && (!completed || failed)
            ? const PlaybackFailure('NETWORK_FAILED')
            : null);
      }
    }

    late void Function() pump;
    late void Function(int) start;
    void advanceIfIdle() {
      if (done.isCompleted ||
          accepted.isNotEmpty ||
          activeSearches != 0 ||
          running != 0 ||
          pending.isNotEmpty ||
          cacheReads != 0) return;
      final next = List.generate(tasks.length, (i) => i)
          .where((i) => !started.contains(i));
      if (next.isNotEmpty) start(next.first);
    }

    Future<T> manualBound<T>(Cancellation t, Duration duration, Future<T> Function() operation) async {
      t.check();
      final done=Completer<T>();
      void abort(){if(!done.isCompleted) done.completeError(const PlaybackFailure('CANCELLED'));}
      final timer=Timer(duration,(){if(!done.isCompleted) done.completeError(const PlaybackFailure('NETWORK_FAILED'));t.cancel();});
      t.attach(abort);
      Future.sync(operation).then((value){if(!done.isCompleted)done.complete(value);},onError:(Object e,StackTrace st){if(!done.isCompleted)done.completeError(e,st);});
      try{return await done.future;}finally{timer.cancel();t.detach(abort);}
    }

    Future<void> inspect(_InspectionTask task) async {
      final resource = task.resource, key = resource.candidate.shareId;
      final checkKey = 'share-check:${resource.candidate.checkKey}';
      final token = Cancellation();
      inspecting.attach(token.cancel);
      try {
        token.check();
        searchTrace('inspectStart', {
          'provider': providers[task.source].id,
          'keyword': task.query.keyword,
          'shareKey': searchShareKey(key),
          'deduplicated': seen.length,
          'cached': task.cached,
          'running': running,
          'elapsedMs': elapsed.elapsedMilliseconds
        });
        final useful = await inspectCandidate(
            providers[task.source].id,
            token,
            () => exhaustive ? manualBound(token,inspectionTimeout,()=>accept(resource,token)) : accept(resource, token).timeout(inspectionTimeout,
                    onTimeout: () {
                  token.cancel();
                  throw const PlaybackFailure('NETWORK_FAILED');
                }));
        if (done.isCompleted) return;
        searchTrace('inspectResult', {
          'provider': providers[task.source].id,
          'keyword': task.query.keyword,
          'useful': useful,
          'elapsedMs': elapsed.elapsedMilliseconds
        });
        onInspection?.call(resource, useful ? 'VALID' : 'UNVERIFIED');
        if (!useful) return;
        // This is scheduling evidence, never permission to skip live validation.
        if (rememberInspection) {
          await storage?.write(checkKey, {
            'state': 'ok',
            'checkedAt': DateTime.now().toIso8601String()
          }).catchError((Object _) {});
        }
        if (done.isCompleted) return;
        accepted.removeWhere((r) => r.candidate.shareId == key);
        accepted.add(resource);
        onAccepted?.call(resource);
        if (!exhaustive) settleTimer ??= Timer(settleAfterFirst, () => finish());
        if (settleTimer != null && !timers.contains(settleTimer)) timers.add(settleTimer!);
        if (!exhaustive && (accepted.length >= enough || satisfied?.call() == true)) finish();
      } on PlaybackFailure catch (e) {
        if (done.isCompleted) return;
        searchTrace('inspectFailure', {
          'provider': providers[task.source].id,
          'keyword': task.query.keyword,
          'kind': e.kind,
          'elapsedMs': elapsed.elapsedMilliseconds
        });
        onInspection?.call(resource, e.kind == 'LINK_BAD' ? 'INVALID' : 'TEMPORARY');
        if (!liveOnly && e.kind == 'LINK_BAD') {
          await storage?.write(checkKey, {
            'state': 'bad',
            'checkedAt': DateTime.now().toIso8601String()
          }).catchError((Object _) {});
        }
        if (e.kind == 'AUTH_REQUIRED') {
          finish(e);
        } else if (e.kind == 'NETWORK_FAILED') {
          failed = true;
        }
      } catch (_) {
        if (!done.isCompleted) { failed = true; onInspection?.call(resource, 'TEMPORARY'); }
      } finally {
        inspecting.detach(token.cancel);
        token.cancel();
        running--;
        runningBySource[task.source]--;
        pump();
        advanceIfIdle();
        completeIfFinished();
      }
    }

    pump = () {
      if (done.isCompleted || admissionClosed) return;
      pending.sort((a, b) {
        final order = b.priority.compareTo(a.priority);
        return order == 0 ? a.sequence.compareTo(b.sequence) : order;
      });
      while (running < 6) {
        final index = pending.indexWhere((t) => runningBySource[t.source] < 2);
        if (index < 0) break;
        final task = pending.removeAt(index);
        running++;
        runningBySource[task.source]++;
        unawaited(inspect(task));
      }
    };

    Future<void> enqueue(_SearchTask task, List<SearchResource> results,
        {required bool cached}) async {
      // Read local check evidence together before selecting the first batch.
      final ranked = await Future.wait(results.take(80).map((resource) async {
        if (!cached) onDiscovered?.call(resource);
        final check = liveOnly ? null :
            await storage?.read('share-check:${resource.candidate.checkKey}');
        final at = DateTime.tryParse('${check?['checkedAt'] ?? ''}');
        final recent = at != null &&
            DateTime.now().difference(at) <
                (check?['state'] == 'bad'
                    ? const Duration(hours: 1)
                    : const Duration(days: 7));
        if (recent && check?['state'] == 'bad') {
          searchTrace('inspectSkipKnownBad', {
            'provider': providers[task.source].id,
            'keyword': task.query.keyword,
            'shareKey': searchShareKey(resource.candidate.shareId)
          });
          return null;
        }
        return _InspectionTask(
            task.source,
            sequence++,
            task.query,
            resource,
            (candidatePriority?.call(resource) ?? 0) +
                (recent && check?['state'] == 'ok' ? 1000 : 0),
            cached);
      }));
      if (done.isCompleted || admissionClosed) return;
      for (final candidate in ranked.whereType<_InspectionTask>()) {
        final resource = candidate.resource, key = resource.candidate.shareId;
        if (exhaustive && !seen.containsKey(key)) {
          // Reserve four admission slots for each other source: a fast, broad
          // provider must not consume the entire manual budget before the others.
          var reserve=0;
          for(var i=0;i<providers.length;i++) if(i!=task.source) reserve+=(4-admittedBySource[i]).clamp(0,4);
          if(seen.length>=48-reserve) continue;
        }
        if (seen.containsKey(key) &&
            (seen[key]!.isNotEmpty || resource.password.isEmpty)) continue;
        if(!seen.containsKey(key)) admittedBySource[task.source]++;
        seen[key] = resource.password;
        pending.add(candidate);
      }
      pump();
    }

    // Cache reads for every enabled source start now, independently of network
    // staggering. Their candidates still require the same live Quark inspector.
    Future<void> readCache(_SearchTask task) async {
      try {
        final provider = providers[task.source];
        final cached =
            await storage?.read('search:${provider.id}:${task.query.keyword}');
        final resources = <SearchResource>[];
        for (final value
            in ((cached?['resources'] as List?) ?? []).whereType<Map>()) {
          try {
            final s = ShareCandidate.fromJson(Map<String, dynamic>.from(value));
            resources.add(SearchResource(
                title: s.name,
                shareUrl: s.uri,
                providerId: provider.id,
                password: s.password,
                datetime: s.sourceTime));
          } catch (_) {}
        }
        if (resources.isNotEmpty) {
          searchTrace('cachedCandidates', {
            'provider': provider.id,
            'keyword': task.query.keyword,
            'count': resources.length,
            'elapsedMs': elapsed.elapsedMilliseconds
          });
          await enqueue(task, resources, cached: true);
        }
      } finally {
        cacheReads--;
        advanceIfIdle();
        completeIfFinished();
      }
    }

    Future<void> run(int index, Cancellation search) async {
      final task = tasks[index], provider = providers[tasks[index].source];
      final state = health.putIfAbsent(provider.id, SearchProviderHealth.new);
      try {
        final results = await _searchCandidate(
            provider.id,
            search,
            () => exhaustive ? manualBound(search,searchTimeout,()=>provider.search(task.query,cancellation:search)) : provider
                    .search(task.query, cancellation: search)
                    .timeout(searchTimeout, onTimeout: () {
                  search.cancel();
                  throw const PlaybackFailure('NETWORK_FAILED');
                }));
        if (done.isCompleted || admissionClosed) return;
        completed = true;
        state.lastSuccessAt = DateTime.now();
        state.consecutiveFailures = 0;
        searchTrace('rawCandidates', {
          'provider': provider.id,
          'keyword': task.query.keyword,
          'count': results.length
        });
        if (results.isNotEmpty && storage != null) {
          unawaited(storage!.write(
              'search:${provider.id}:${task.query.keyword}', {
            'resources': results.map((r) => r.candidate.toJson()).toList()
          }).catchError((Object _) {}));
        }
        await enqueue(task, results, cached: false);
        // Empty results can advance the next source without waiting 2 seconds.
        if (results.isEmpty && task.source + 1 < providers.length)
          start(index + 1);
      } catch (e) {
        if (done.isCompleted || admissionClosed) return;
        failed = true;
        state.lastFailureAt = DateTime.now();
        state.consecutiveFailures++;
        searchTrace('providerFailure', {
          'provider': provider.id,
          'keyword': task.query.keyword,
          'kind': e is PlaybackFailure ? e.kind : e.runtimeType.toString()
        });
        if (task.source + 1 < providers.length) start(index + 1);
      } finally {
        search.cancel();
        activeSearches--;
        // If this alias has exhausted all sources and no check is pending,
        // start the other alias now rather than waiting for its hedge timer.
        advanceIfIdle();
        completeIfFinished();
      }
    }

    start = (index) {
      if (done.isCompleted ||
          admissionClosed ||
          index >= tasks.length ||
          !started.add(index)) return;
      if (accepted.isNotEmpty && tasks[index].query.keyword != query.keyword)
        return;
      activeSearches++;
      final token = Cancellation();
      searches.add(token);
      unawaited(run(index, token));
    };
    for (var index = 1; index < tasks.length; index++) {
      final alias = index ~/ providers.length;
      final delay = stagger * tasks[index].source + queryStagger * alias;
      timers.add(Timer(delay, () => start(index)));
    }
    timers.add(Timer(discoveryTimeout ?? collectionTimeout, () {
      if (exhaustive) { finish(accepted.isEmpty ? const PlaybackFailure('NETWORK_FAILED') : null); return; }
      if (accepted.isNotEmpty) {
        finish();
        return;
      }
      admissionClosed = true;
      pending.clear();
      searchTrace('inspectionDrain', {
        'keyword': query.keyword,
        'deduplicated': seen.length,
        'elapsedMs': elapsed.elapsedMilliseconds
      });
      for (final search in searches) {
        search.cancel();
      }
      timers.add(Timer(
          inspectionTimeout,
          () => finish(accepted.isEmpty
              ? const PlaybackFailure('NETWORK_FAILED')
              : null)));
      completeIfFinished();
    }));
    cacheReads = storage == null || liveOnly ? 0 : tasks.length;
    if (storage != null && !liveOnly) {
      for (final task in tasks) {
        unawaited(readCache(task).catchError((Object _) {}));
      }
    }
    if (tasks.isNotEmpty) start(0);
    completeIfFinished();
    try {
      return await done.future;
    } finally {
      cancellation?.detach(abort);
    }
  }
}
