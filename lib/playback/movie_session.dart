import 'dart:io';
import 'source_health.dart';
import 'playback_priority.dart';
import 'archive_rescue.dart';
import 'provenance_qualification.dart';
import 'candidate_qualification.dart';
import 'dart:async';
import 'candidate_display_policy.dart';
import 'package:flutter/foundation.dart';
import '../models/content_item.dart';
import 'context_qualification.dart';
import 'discovery_storage.dart';
import 'frozen_movie_sources.dart';
import 'local_range_proxy.dart';
import 'media_readiness.dart';
import 'pansou.dart';
import 'quark_resolver.dart';
import 'resource.dart';
import 'search_trace.dart';

enum MovieResourceState {
  searching,
  playableSearching,
  ready,
  suspectedOnly,
  temporarilyUnavailable,
  noResource
}

class VerifiedMovieResource {
  final ShareFile file;
  final Qualification qualification;
  final ResolvedMedia media;
  final bool userConfirmed;
  final DateTime verifiedAt;
  VerifiedMovieResource(this.file, this.qualification, this.media,
      {this.userConfirmed = false})
      : verifiedAt = DateTime.now();
  bool get fresh =>
      DateTime.now().difference(verifiedAt) < const Duration(seconds: 90);
  String get label => [
        if (qualification.resolution != null)
          qualification.resolution == 2160
              ? '4K'
              : '${qualification.resolution}P',
        ...qualification.tags.where((v) => !RegExp('HEVC|265|AV1').hasMatch(v)),
        '${(file.size / 1e9).toStringAsFixed(1)} GB'
      ].join(' · ');
}

/// One movie owns discovery. An external player only borrows a verified file;
/// returning from that player does not dispose the movie's queue or choices.
class SuspectedMovieResource {
  final ShareFile file;
  final Qualification qualification;
  SuspectedMovieResource(this.file, this.qualification);
}

class MovieSession extends ChangeNotifier {
  final String id;
  ContentItem movie;
  final QuarkShareResolver quark;
  final FrozenMovieSources sources;
  final MediaReadiness readiness;
  final ResourceDiscoveryStorage storage;
  final providerTerminalStates = <String, String>{};
  String _providerKey(MovieSourceSpec spec) =>
      '${spec.id}:${spec.deep ? 'deep' : 'fast'}';
  void _resetProviderStates() {
    providerTerminalStates.clear();
    for (final spec in FrozenMovieSources.specs)
      providerTerminalStates[_providerKey(spec)] = 'NOT_LAUNCHED';
  }

  final lifetime = Cancellation();
  final resources = <VerifiedMovieResource>[];
  final archives = <ShareFile>[];
  final manualArchives = <ShareFile>[];
  bool archiveLoading = false,
      _archiveDeepExpanded = false;
  int _fastInspected = 0, _deepInspected = 0;
  final _candidateDeep = <String, bool>{};
  final suspected = <SuspectedMovieResource>[];
  final _evidence = <String, (ShareFile, Qualification, List<ShareFile>)>{};
  final _candidateStages = <String, Cancellation>{},
      _candidatePriority = <String, int>{};
  Cancellation? _background;
  Timer? _backgroundDeadline;
  String? _manualSelection;
  bool _aliasExpansion = false;
  int _retained = 0, _deepRetained = 0, _deepBaseline = 0, _deepAttempt = 0;
  final _activeShares = <String>{}, _promotedShares = <String>{};
  bool get discovering =>
      loading ||
      archiveLoading ||
      deepLoading ||
      _revalidating ||
      _cachePending ||
      _active > 0 ||
      _providersPending > 0 ||
      _queue.isNotEmpty;
  int get attemptGeneration => _generation;
  int get suspectedShareCount =>
      displayedSuspected.map((r) => r.file.share.shareId).toSet().length;
  bool get deepHadNewResources =>
      resources.length + suspected.length > _deepBaseline;
  final _queue = <ShareCandidate>[],
      _seen = <String>{},
      _activeProviders = <String, int>{};
  final _tokens = <Cancellation>{};
  VerifiedMovieResource? defaultResource;
  bool _revalidating = false, _cachePending = false;
  final _timings = <String>{};
  int _attemptStartedMs = 0;
  void _mark(String metric) {
    if (_timings.add(metric))
      searchTrace('movieLatency', {
        'sessionId': id,
        'generation': _generation,
        'metric': metric,
        'elapsedMs': _clock.elapsedMilliseconds - _attemptStartedMs
      });
  }

  bool locked = false,
      loading = true,
      deepLoading = false,
      playing = false,
      _disposed = false;
  int _active = 0, _providersPending = 0, _generation = 0;
  DateTime? _playStarted;
  Timer? _deadline, _expiry, _playbackWake;
  Cancellation? _fast, _deep;
  String? _error;
  String? get error => defaultResource != null || discovering
      ? null
      : FrozenMovieSources.unconfigured
          ? const PlaybackFailure('NO_SOURCE').message
          : _error;
  int _transportFailures = 0;
  static bool sourcesUnavailable(Iterable<String> states) {
    final completed = states.where((s) => !['NOT_LAUNCHED','SKIPPED','CANCELLED'].contains(s)).toList();
    return completed.isNotEmpty && completed.every((s) =>
        ['TIMEOUT','RATE_LIMITED','COOLDOWN','NETWORK_ERROR'].contains(s));
  }
  List<VerifiedMovieResource> get displayedResources {
    final rows = <VerifiedMovieResource>[];
    // Locked selection wins presentation equivalence without changing its identity.
    for (final r in [if (defaultResource != null) defaultResource!, ...resources]) {
      if (!rows.any((v) => v.file.sameLogicalRelease(r.file))) rows.add(r);
    }
    return rows;
  }
  List<SuspectedMovieResource> get displayedSuspected {
    final rows = <SuspectedMovieResource>[];
    for (final r in suspected) {
      if (!resources.any((v) => v.file.sameLogicalRelease(r.file)) &&
          !rows.any((v) => v.file.sameLogicalRelease(r.file))) rows.add(r);
    }
    return rows;
  }
  MovieResourceState get state => defaultResource == null
      ? (suspected.any((r)=>!r.qualification.confirmed) || !discovering && suspected.isNotEmpty
          ? MovieResourceState.suspectedOnly
          : discovering
              ? MovieResourceState.searching
              : _transportFailures > 0 || sourcesUnavailable(providerTerminalStates.values) ? MovieResourceState.temporarilyUnavailable : MovieResourceState.noResource)
      : locked &&
              (defaultResource!.qualification.goodEnough ||
                  defaultResource!.userConfirmed)
          ? MovieResourceState.ready
          : MovieResourceState.playableSearching;
  MovieSession(this.id, this.movie, this.quark, this.sources, this.readiness,
      this.storage) {
    _resetProviderStates();
  }
  final _clock = Stopwatch()..start();
  void _changed() {
    if (!_disposed && !lifetime.cancelled) notifyListeners();
  }

  void updateMetadata(ContentItem value) {
    if (_disposed || value.key != movie.key) return;
    final before = movie.trustedAliases.length;
    movie = value.fillMissing(movie);
    _reconsiderSuspected();
    if (!_aliasExpansion &&
        movie.trustedAliases.length > before &&
        _background?.cancelled == false) {
      _aliasExpansion = true;
      for (final spec in FrozenMovieSources.specs.where((s) => !s.deep)) {
        _providersPending++;
        unawaited(_search(spec, _background!, _generation));
      }
    }
    searchTrace('movieMetadataUpdated', {
      'sessionId': id,
      'aliases': movie.trustedAliases,
      'originalTitle': movie.originalTitle,
      'tmdbId': movie.providerIds['tmdb'],
      'runtime': movie.runtimeMinutes
    });
  }

  void retry() {
    if (_disposed || loading) return;
    _generation++;
    _resetProviderStates();
    if (_fast != null) lifetime.detach(_fast!.cancel);
    if (_deep != null) lifetime.detach(_deep!.cancel);
    if (_background != null) lifetime.detach(_background!.cancel);
    _fast?.cancel();
    _deep?.cancel();
    _background?.cancel();
    _deadline?.cancel();
    _backgroundDeadline?.cancel();
    for (final t in _tokens.toList()) {
      t.cancel();
    }
    _tokens.clear();
    _queue.clear();
    _seen.clear();
    _activeProviders.clear();
    _activeShares.clear();
    _promotedShares.clear();
    _candidateStages.clear();
    _candidatePriority.clear();
    _active = 0;
    _providersPending = 0;
    _retained = 0;
    _fastInspected = 0;
    _deepInspected = 0;
    _archiveDeepExpanded = false;
    archiveLoading = false;
    archives.clear();
    manualArchives.clear();
    _candidateDeep.clear();
    _deepRetained = 0;
    _aliasExpansion = false;
    deepLoading = false;
    loading = true;
    _cachePending = false;
    _error = null;
    _transportFailures = 0;
    _changed();
    searchTrace('movieRetry', {'sessionId': id, 'nextGeneration': _generation});
    unawaited(PlaybackPriority.shared.inBackground(()=>_start(generation: _generation)));
  }

  void start() {
    searchTrace('movieSessionStart', {'sessionId': id, 'movie': movie.title});
    unawaited(PlaybackPriority.shared.inBackground(_start));
  }

  Future<T> _await<T>(Future<T> work, Cancellation token) async {
    final cancelled = Completer<T>();
    void abort() {
      if (!cancelled.isCompleted)
        cancelled.completeError(const PlaybackFailure('CANCELLED'));
    }

    token.attach(abort);
    try {
      return await Future.any([work, cancelled.future]);
    } finally {
      token.detach(abort);
    }
  }

  Future<void> _start({int? generation}) async {
    generation ??= ++_generation;
    final attempt = generation;
    await ContextQualifier.load();
    if (_disposed || attempt != _generation) return;
    _attemptStartedMs = _clock.elapsedMilliseconds;
    _timings.clear();
    _fast = Cancellation();
    lifetime.attach(_fast!.cancel);
    _background = Cancellation();
    lifetime.attach(_background!.cancel);
    _backgroundDeadline?.cancel();
    _backgroundDeadline = Timer(const Duration(seconds: 75), () {
      _background?.cancel();
      _queue.removeWhere((c) => _candidateStages[c.shareId]?.cancelled == true);
      loading = false;
      _changed();
    });
    _deadline = Timer(const Duration(seconds: 15), () {
      _fast?.cancel();
      loading = false;
      _changed();
    });
    _expiry?.cancel();
    _expiry = Timer.periodic(const Duration(seconds: 30), (_) {
      if (_disposed || playing) return;
      if (defaultResource != null &&
          !defaultResource!.fresh &&
          !_revalidating) {
        final selected = defaultResource!;
        _revalidating = true;
        _changed();
        unawaited(_revalidateSelected(selected, attempt).whenComplete(() {
          if (attempt == _generation) {
            _revalidating = false;
            _changed();
          }
        }));
      }
    });
    _cachePending = true;
    unawaited(_revalidateCached(attempt).whenComplete(() {
      if (!_disposed && attempt == _generation) {
        _cachePending = false;
        _pump(attempt);
      }
    }));
    for (final spec in FrozenMovieSources.specs.where((s) => !s.deep)) {
      _providersPending++;
      unawaited(_search(spec, _fast!, attempt));
    }
  }

  Future<void> _search(
      MovieSourceSpec spec, Cancellation stage, int generation) async {
    if (generation == _generation)
      providerTerminalStates[_providerKey(spec)] = 'SCHEDULED';
    final token = Cancellation();
    stage.attach(token.cancel);
    _tokens.add(token);
    Timer? limit;
    bool timedOut = false;
    String terminal = 'CANCELLED';
    final started = _clock.elapsedMilliseconds;
    int? launchedAt;
    searchTrace('movieProviderScheduled', {
      'sessionId': id,
      'provider': spec.id,
      'deep': spec.deep,
      'generation': generation,
      'staggerMs': spec.staggerMs
    });
    try {
      final due = Completer<void>();
      final stagger = Timer(Duration(milliseconds: spec.staggerMs), () {
        if (!due.isCompleted) due.complete();
      });
      void abortDelay() {
        stagger.cancel();
        if (!due.isCompleted) due.complete();
      }

      token.attach(abortDelay);
      try {
        await due.future;
      } finally {
        token.detach(abortDelay);
        stagger.cancel();
      }
      token.check();

      launchedAt = _clock.elapsedMilliseconds;
      if (generation == _generation)
        providerTerminalStates[_providerKey(spec)] = 'RUNNING';
      searchTrace('movieProviderLaunch', {
        'sessionId': id,
        'generation': generation,
        'provider': spec.id,
        'deep': spec.deep,
        'elapsedMs': _clock.elapsedMilliseconds
      });
      limit = Timer(Duration(milliseconds: spec.deep ? 18000 : 8500), () {
        timedOut = true;
        token.cancel();
      });
      final owner =
          '$id:$generation:${spec.deep ? 'deep$_deepAttempt' : 'fast'}:${spec.id}';
      if (sources.alreadySucceeded(owner)) {
        terminal = 'SKIPPED';
        return;
      }
      final candidates =
          await _await(sources.search(spec, movie, token, owner), token);
      token.check();
      if (generation != _generation || _disposed) return;
      terminal = candidates.isEmpty ? 'ZERO_RESULT' : 'SUCCESS';
      if (candidates.isNotEmpty) _mark('T_candidate_first_plausible');
      for (var index = 0; index < candidates.length; index++) {
        final c = candidates[index];
        // Retention is cheap evidence, not the Inspector request budget. A
        // delayed source must not lose every row to earlier low-priority rows.
        if ((spec.deep ? _deepRetained >= 24 : _retained >= 48) ||
            !_seen.add(c.shareId)) {
          searchTrace('movieCandidateSkipped', {
            'sessionId': id,
            'provider': spec.id,
            'shareKey': searchShareKey(c.shareId),
            'reason': _seen.contains(c.shareId) ? 'DEDUPE' : 'TOTAL_BUDGET'
          });
          continue;
        }
        if (spec.deep)
          _deepRetained++;
        else
          _retained++;
        _candidateDeep[c.shareId] = spec.deep;
        _candidateStages[c.shareId] = spec.deep ? stage : _background!;
        _candidatePriority[c.shareId] = spec.main
            ? (index < 2
                ? (spec.deep ? 0 : 1)
                : index < 4
                    ? 2
                    : 3)
            : spec.deep
                ? (index < spec.limit ? 0 : 2)
                : index < spec.limit
                    ? 1
                    : 2;
        _queue.add(c);
        searchTrace('movieCandidateQueued', {
          'sessionId': id,
          'provider': spec.id,
          'rank': index + 1,
          'priority': _candidatePriority[c.shareId],
          'shareId': c.shareId,
          'deep': spec.deep
        });
      }
      searchTrace('movieSessionSource', {
        'sessionId': id,
        'provider': spec.id,
        'candidates': candidates.length
      });
    } catch (e) {
      final kind = e is PlaybackFailure
          ? e.kind
          : e.toString().contains('TIMEOUT')
              ? 'TIMEOUT'
              : e.toString().contains('RATE_LIMITED')
                  ? 'RATE_LIMITED'
                  : 'NETWORK_ERROR';
      terminal = timedOut || kind == 'TIMEOUT'
          ? 'TIMEOUT'
          : kind == 'SOURCE_COOLDOWN'
              ? 'COOLDOWN'
              : kind == 'RATE_LIMITED'
                  ? 'RATE_LIMITED'
                  : kind == 'CANCELLED'
                      ? 'CANCELLED'
                      : 'NETWORK_ERROR';
      searchTrace('movieSourceFailure', {
        'sessionId': id,
        'provider': spec.id,
        'kind': e is PlaybackFailure ? e.kind : e.runtimeType.toString(),
        'elapsedMs': _clock.elapsedMilliseconds
      });
      if (e is PlaybackFailure && e.kind == 'AUTH_REQUIRED') _error = e.message;
    } finally {
      searchTrace('movieProviderTerminal', {
        'sessionId': id,
        'generation': generation,
        'provider': spec.id,
        'deep': spec.deep,
        'status': terminal,
        'responseMs': launchedAt == null
            ? null
            : _clock.elapsedMilliseconds - launchedAt,
        'totalMs': _clock.elapsedMilliseconds - started
      });
      final health = switch (terminal) {
        'SUCCESS' => 'ok',
        'ZERO_RESULT' => 'empty',
        'NETWORK_ERROR' || 'TIMEOUT' || 'RATE_LIMITED' => 'fail',
        _ => null
      };
      if (health != null && launchedAt != null) {
        SourceHealthStore.shared?.recordSearch(spec.id, health, _clock.elapsedMilliseconds - launchedAt);
      }
      limit?.cancel();
      stage.detach(token.cancel);
      _tokens.remove(token);
      if (generation == _generation) {
        providerTerminalStates[_providerKey(spec)] = terminal;
        _providersPending--;
        _pump(generation);
      }
    }
  }

  void _pump(int generation) {
    if (_disposed || playing || lifetime.cancelled || generation != _generation) return;
    _queue.sort((a, b) => (_candidatePriority[a.shareId] ?? 2)
        .compareTo(_candidatePriority[b.shareId] ?? 2));
    final onlyBackground = _queue.isNotEmpty &&
        (_candidatePriority[_queue.first.shareId] ?? 2) >= 2;
    if (onlyBackground && _providersPending > 0 && defaultResource == null)
      return;
    final maxConcurrent = playing || locked || onlyBackground ? 1 : 3;
    if (playing &&
        DateTime.now().difference(_playStarted!) <
            const Duration(seconds: 15)) {
      _playbackWake?.cancel();
      _playbackWake =
          Timer(const Duration(seconds: 1), () => _pump(generation));
      return;
    }
    while (_active < maxConcurrent && _queue.isNotEmpty) {
      final index = _queue.indexWhere((c) =>
          (_activeProviders[c.source] ?? 0) < (FrozenMovieSources.isMain(c.source) ? 2 : 1));
      if (index < 0) break;
      final c = _queue.removeAt(index),
          stage = _candidateStages[c.shareId] ?? _background!;
      if (stage.cancelled) continue;
      final deep = _candidateDeep[c.shareId] == true;

      if (deep ? _deepInspected >= 8 : _fastInspected >= 12) {
        searchTrace('movieInspectorBudget',
            {'sessionId': id, 'provider': c.source, 'deep': deep});
        continue;
      }
      if (deep)
        _deepInspected++;
      else
        _fastInspected++;
      _active++;
      _activeProviders.update(c.source, (n) => n + 1, ifAbsent: () => 1);
      _activeShares.add(c.shareId);
      unawaited(_inspect(c, stage, generation).whenComplete(() {
        if (generation == _generation) {
          _active--;
          final count = _activeProviders[c.source] ?? 1;
          if (count <= 1)
            _activeProviders.remove(c.source);
          else
            _activeProviders[c.source] = count - 1;
          _activeShares.remove(c.shareId);
          _pump(generation);
        }
      }));
    }
    if (_active == 0 &&
        _providersPending == 0 &&
        _queue.isEmpty &&
        !_cachePending &&
        !archiveLoading) {
      if (defaultResource == null &&
          archives.isNotEmpty &&
          !_archiveDeepExpanded) {
        _archiveDeepExpanded = true;
        _moreResources(retryKnownShares: false);
        return;
      }
      loading = false;
      deepLoading = false;
      _mark('T_search_terminal');
      searchTrace('movieDiscoverySummary',{'sessionId':id,'verified':resources.length,'candidates':_seen.length,'sources':providerTerminalStates.length,'elapsedMs':_clock.elapsedMilliseconds-_attemptStartedMs});
      _mark('T_terminal');
      searchTrace('movieProviderTerminalSnapshot', {
        'sessionId': id,
        'generation': generation,
        'states': Map<String, String>.from(providerTerminalStates)
      });
      _changed();
    }
  }

  Future<void> _inspect(
      ShareCandidate c, Cancellation stage, int generation) async {
    final token = Cancellation();
    stage.attach(token.cancel);
    lifetime.attach(token.cancel);
    _tokens.add(token);
    var directoryTimedOut=false;
    final timer = Timer(const Duration(seconds: 10),(){directoryTimedOut=true;token.cancel();});
    try {
      final files = await quark.inspectMovie(
          c,
          token,
          (path) =>
              (ContextQualifier.titles(movie)
                      .any((v) => ContextQualifier.titleMatch(v, path))
                  ? 20
                  : 0) +
              (path.contains(movie.year) ? 3 : 0),
          stopWhen: (_) => false);
      token.check();
      timer.cancel();
      searchTrace('movieInspectorFiles', {
        'sessionId': id,
        'provider': c.source,
        'files': files.length,
        'elapsedMs': _clock.elapsedMilliseconds
      });
      searchTrace('movieDirectoryEvidence', {
        'sessionId': id,
        'provider': c.source,
        'shareTitle': c.name,
        'shareKey': searchShareKey(c.shareId),
        'files': [
          for (final f in files)
            {
              'id': f.id,
              'parentId': f.parentId,
              'filename': f.name,
              'path': f.path,
              'size': f.size,
              'duration': f.duration,
              'directory': f.directory
            }
        ]
      });
      // A separate manual collection never feeds the automatic archive budget.
      for (final f in files.where((f) => RecoverableArchivePolicy.admit(movie, f))) {
        if (manualArchives.length < 8 &&
            !manualArchives.any((a) => a.identity.id == f.identity.id)) manualArchives.add(f);
      }
      for (final f in files.where((f) => ArchiveRescue.eligible(movie, f))) {
        if (archives.length < 3 &&
            !archives.any((a) => a.identity.id == f.identity.id))
          archives.add(f);
      }
      for (final f in files.where((f) => f.isVideo).take(6)) {
        final q = _qualify(f, files);
        searchTrace('movieFileQualification', {
          'sessionId': id,
          'provider': c.source,
          'filename': f.name,
          'path': f.path,
          'bytes': f.size,
          'duration': f.duration,
          'targetRuntimeMinutes': movie.runtimeMinutes,
          'yearEvidence': ContextQualifier.years(f.path).toList(),
          'targetYear': movie.year,
          'identity': q.identity,
          'main': q.main,
          'confidence': q.confidence,
          'disposition': CandidateQualification.classify(movie, f, files, q,
              confirmedDurations: resources
                  .where((r) => !r.userConfirmed)
                  .map((r) => r.file.duration)).name,
          'sourceTitle': c.name,
          'resolution': q.resolution,
          'quality': q.tier,
          'reasons': q.reasons,
          'normalizedPath': ContextQualifier.norm(f.path),
          'titleProcessing': ContextQualifier.phonetic(movie.title, f.path),
          'aliases': ContextQualifier.titles(movie)
        });
      }
      for (final f in files.where((f) => f.isVideo)) {
        if (_evidence.length >= 48 && !_evidence.containsKey(f.identity.id))
          break;
        _evidence[f.identity.id] = (f, _qualify(f, files), files);
      }
      _reconsiderSuspected();
      final qualified = [
        for (final file in files.where((f) => f.isVideo))
          (file, _qualify(file, files))
      ].where((v) => v.$2.confirmed).toList()
        ..sort((a, b) => compareEvidence(b.$1,b.$2,a.$1,a.$2));
      if (qualified.isNotEmpty) {
        _mark('T_candidate_first_confirmable');
        _mark('T_confirmable');
      }
      searchTrace('movieQualified', {
        'sessionId': id,
        'provider': c.source,
        'confirmed': qualified.length,
        'elapsedMs': _clock.elapsedMilliseconds
      });
      for (final (file, q) in qualified.take(2)) {
        if (resources.any((r) => r.file.identity.id == file.identity.id))
          continue;
        try {
          searchTrace('movieMediaPrepareStart', {
            'sessionId': id,
            'provider': c.source,
            'filename': file.name,
            'elapsedMs': _clock.elapsedMilliseconds - _attemptStartedMs
          });
          final signClock = Stopwatch()..start();
          timer.cancel();
          final media = await PlaybackPriority.shared.readOnly(token,()=>readiness.prepare(quark,file,token));
          searchTrace('movieMediaPrepareEnd', {
            'sessionId': id,
            'provider': c.source,
            'elapsedMs': signClock.elapsedMilliseconds
          });
          
          token.check();
          _mark('T_first_media_verified');
          if (generation != _generation || _disposed) return;
          _publish(VerifiedMovieResource(file, q, media));
        } catch (e) {
          token.check();
          if (e is PlaybackFailure && e.kind == 'AUTH_REQUIRED') rethrow;
          final transportFailure = e is SocketException || e is TimeoutException || e is PlaybackFailure && ['TIMEOUT', 'NETWORK_TIMEOUT', 'PREFLIGHT_TIMEOUT', 'NETWORK_FAILED', 'BODY_INTERRUPTED', 'RANGE_FAILED'].contains(e.kind);
          if (transportFailure) { _transportFailures++; _error = '资源连接暂时失败，请重试或选择其他资源'; }
          searchTrace('movieFileVerificationFailure', {
            'outcome': transportFailure ? 'TRANSPORT_FAILURE' : 'MEDIA_VERIFICATION_FAILURE',
            'sessionId': id,
            'provider': c.source,
            'filename': file.name,
            'kind': e is PlaybackFailure ? e.kind : e.runtimeType.toString(),
            'backupAvailable':
                qualified.take(2).last.$1.identity.id != file.identity.id
          });
        }
      }
    } catch (e) {
      final network=e is SocketException || e is TimeoutException || e is PlaybackFailure &&
          ['NETWORK_TIMEOUT','NETWORK_FAILED','PREFLIGHT_TIMEOUT','BODY_INTERRUPTED','TIMEOUT'].contains(e.kind);
      if(!_disposed && generation==_generation && (directoryTimedOut || network)) {
        _transportFailures++;_error ='资源目录连接暂时失败，请重试或选择其他资源';_changed();
      }
      searchTrace('movieInspectorFailure', {
        'sessionId': id,
        'provider': c.source,
        'kind': e is PlaybackFailure ? e.kind : e.runtimeType.toString(),
        'elapsedMs': _clock.elapsedMilliseconds
      });
      if (!_disposed && !token.cancelled && generation == _generation &&
          e is PlaybackFailure && e.kind == 'DIRECTORY_NOT_FOUND') {
        _error ??= '资源目录不存在或分享已失效，请选择其他资源';
        _changed();
      }
      if (!_disposed && !token.cancelled && generation == _generation &&
          e is PlaybackFailure && e.kind == 'AUTH_REQUIRED') {
        _error = e.message;
        _changed();
      }
    } finally {
      timer.cancel();
      stage.detach(token.cancel);
      lifetime.detach(token.cancel);
      _tokens.remove(token);
    }
  }

  void _publish(VerifiedMovieResource resource) {
    _mark('T_first_media_verified');
    _transportFailures = 0;
    _error = null;
    _mark('T_first_playable');
    _mark('T_playable');
    _mark('T_media_verified');
    if (resource.qualification.hq) {
      _mark('T_first_HQ');
      _mark('T_HQ');
    }
    if (_disposed || !resource.userConfirmed && _doesNotPlay(resource.file)) return;
    final index = resources
        .indexWhere((r) => r.file.identity.id == resource.file.identity.id);
    if (index >= 0 && resources[index].userConfirmed && !resource.userConfirmed)
      resource = VerifiedMovieResource(
          resource.file, resource.qualification, resource.media,
          userConfirmed: true);
    if (index >= 0)
      resources[index] = resource;
    else
      resources.add(resource);
    if (defaultResource?.file.identity.id == resource.file.identity.id)
      defaultResource = resource;
    if (_manualSelection == null && !playing &&
        (defaultResource == null || compare(resource,defaultResource!) > 0)) {
      defaultResource = resource;
      locked = resource.qualification.goodEnough;
    }
    if (locked) _extendBackgroundBudget();
    resources.sort((a,b)=>compare(b,a));
    searchTrace('movieSessionReady', {
      'sessionId': id,
      'movie': movie.title,
      'locked': locked,
      'resources': resources.length,
      'filename': resource.file.name,
      'quality': resource.qualification.tier,
      'elapsedMs': _clock.elapsedMilliseconds
    });
    _reconsiderSuspected();
    _changed();
    unawaited(_save().catchError((Object _) {}));
  }

  // Compiled once; compareEvidence runs inside every resource sort.
  static final _dvTag = RegExp(r'^(DV|DOVI|DOLBY[ ._-]*VISION)$',caseSensitive:false);
  static final _modernCodecTag = RegExp(r'HEVC|265|AV1',caseSensitive:false);
  /// A total order over verified, identity-qualified movies. 60 GB is a target, not admission.
  static int compareEvidence(ShareFile a, Qualification aq, ShareFile b, Qualification bq) {
    int range(Qualification q) => q.tags.any((v)=>_dvTag.hasMatch(v)) ? 3
        : q.tags.any((v)=>v.toUpperCase().contains('HDR') || v.toUpperCase()=='HLG') ? 2 : 1;
    int target(ShareFile f) => f.size>0 && f.size<=60000000000 ? 1:0;
    final dimensions=[
      aq.preferenceFit.compareTo(bq.preferenceFit),
      (aq.resolution??0).compareTo(bq.resolution??0),
      (aq.hq?1:0).compareTo(bq.hq?1:0),
      target(a).compareTo(target(b)), range(aq).compareTo(range(bq)),
      a.size.compareTo(b.size), aq.qualityScore.compareTo(bq.qualityScore),
      (aq.tags.any((v)=>_modernCodecTag.hasMatch(v))?1:0)
          .compareTo(bq.tags.any((v)=>_modernCodecTag.hasMatch(v))?1:0),
    ];
    for(final value in dimensions){if(value!=0)return value;}
    return b.identity.id.compareTo(a.identity.id);
  }
  static int compare(VerifiedMovieResource a,VerifiedMovieResource b) => compareEvidence(a.file,a.qualification,b.file,b.qualification);

  Future<void> _save() async {
    await storage.write('qualified-movie:${movie.key}', {
      'checkedAt': DateTime.now().toIso8601String(),
      'resources': [
        for (final r in resources.where((r) => !r.userConfirmed))
          {
            'share': r.file.share.toJson(),
            'fileId': r.file.id,
            'parentId': r.file.parentId,
            'path': r.file.path,
            'filename': r.file.name,
            'filesize': r.file.size,
            'duration': r.file.duration,
            'accountOwned': r.file.accountOwned,
            'provenance': r.file.provenance?.toJson(),
            'ancestorFids': r.file.ancestorFids
          }
      ]
    });
  }

  Future<void> _revalidateCached(int generation) async {
    try {
      final cache = await storage.read('qualified-movie:${movie.key}');
      final time = DateTime.tryParse('${cache?['checkedAt']}');
      if (time == null ||
          DateTime.now().difference(time) > const Duration(days: 7)) return;
      for (final row
          in ((cache?['resources'] as List?) ?? []).whereType<Map>().take(2)) {
        if (_disposed || generation != _generation) return;
        final share =
            ShareCandidate.fromJson(Map<String, dynamic>.from(row['share']));
        final stage = lifetime;
        if (stage.cancelled) return;
        // Cache is only a stable identity hint. No cached signature is READY.
        final token = Cancellation();
        stage.attach(token.cancel);
        _tokens.add(token);
        final timer = Timer(const Duration(seconds: 10), token.cancel);
        try {
          final cached = ShareFile(
              share: share,
              id: '${row['fileId']}',
              parentId: '${row['parentId']}',
              name: '${row['filename']}',
              size: (row['filesize'] as num? ?? 0).toInt(),
              path: '${row['path']}',
              accountOwned: row['accountOwned'] == true,
              provenance: row['provenance'] is Map
                  ? ResourceProvenance.fromJson(row['provenance'])
                  : null,
              ancestorFids:
                  (row['ancestorFids'] as List? ?? []).cast<String>());
          final files = await quark.listResource(cached, token);
          final found = files.where((f) => f.id == row['fileId']).firstOrNull;
          if (found == null) continue;
          final file = ShareFile(
              share: share,
              id: found.id,
              parentId: found.parentId,
              name: found.name,
              size: found.size,
              duration: found.duration,
              path: '${row['path']}',
              accountOwned: cached.accountOwned,
              provenance: cached.provenance,
              ancestorFids: cached.ancestorFids);
          final q = _qualify(file, [...files, file]);
          if (!q.confirmed) continue;
          timer.cancel();
          final media = await PlaybackPriority.shared.readOnly(token,()=>readiness.prepare(quark,file,token));
          token.check();
          if (!_disposed && generation == _generation)
            _publish(VerifiedMovieResource(file, q, media));
        } finally {
          timer.cancel();
          stage.detach(token.cancel);
          _tokens.remove(token);
        }
      }
    } catch (_) {}
  }

  Future<void> _revalidateSelected(
      VerifiedMovieResource selected, int generation) async {
    final token = Cancellation();
    lifetime.attach(token.cancel);
    _tokens.add(token);
    final timer = Timer(const Duration(seconds: 12), token.cancel);
    try {
      final files = await quark.listResource(selected.file, token);
      final found = files.where((f) => f.id == selected.file.id).firstOrNull;
      if (found == null) {
        _removeUnavailable(selected, generation, token);
        return;
      }
      final file = ShareFile(
          share: selected.file.share,
          id: found.id,
          parentId: found.parentId,
          name: found.name,
          size: found.size,
          duration: found.duration,
          path: selected.file.path,
          accountOwned: selected.file.accountOwned,
          provenance: selected.file.provenance,
          ancestorFids: selected.file.ancestorFids);
      final q = _qualify(file, [...files, file]);
      final disposition = CandidateQualification.classify(
          movie, file, [...files, file], q,
          confirmedDurations: resources
              .where((r) => !r.userConfirmed)
              .map((r) => r.file.duration));
      if (disposition == CandidateDisposition.rejected ||
          !selected.userConfirmed && !q.confirmed) return;
      timer.cancel();
      final media = await PlaybackPriority.shared.readOnly(token,()=>readiness.prepare(quark,file,token));
      token.check();
      if (_disposed ||
          generation != _generation ||
          defaultResource?.file.identity.id != selected.file.identity.id)
        return;
      final fresh = VerifiedMovieResource(file, q, media,
          userConfirmed: selected.userConfirmed);
      final index =
          resources.indexWhere((r) => r.file.identity.id == file.identity.id);
      if (index >= 0) resources[index] = fresh;
      defaultResource = fresh;
      _changed();
    } catch (e) {
      if (e is PlaybackFailure && const ['LINK_BAD', 'RESOURCE_GONE'].contains(e.kind)) {
        _removeUnavailable(selected, generation, token);
      }
    } finally {
      timer.cancel();
      lifetime.detach(token.cancel);
      _tokens.remove(token);
    }
  }

  void _removeUnavailable(VerifiedMovieResource selected, int generation, Cancellation token) {
    final id = selected.file.identity.id;
    if (_disposed || playing || token.cancelled || generation != _generation ||
        defaultResource?.file.identity.id != id) return;
    resources.removeWhere((resource) => resource.file.identity.id == id);
    if (_manualSelection == id) _manualSelection = null;
    defaultResource = resources.isEmpty ? null : resources.reduce(
        (best, candidate) => compare(candidate, best) > 0 ? candidate : best);
    locked = defaultResource?.qualification.goodEnough == true ||
        defaultResource?.userConfirmed == true;
    _changed();
  }

  final _unplayable = <ShareFile>[];
  bool _doesNotPlay(ShareFile f) => _unplayable.any((bad) =>
      bad.identity.id == f.identity.id || bad.sameLogicalRelease(f) || (bad.size - f.size).abs() < 1 << 20);
  /// Whether [selected] has another copy to give way to.
  bool hasOther(VerifiedMovieResource selected) => resources.any((r) =>
      r.file.identity.id != selected.file.identity.id && !r.file.sameLogicalRelease(selected.file) &&
      (r.file.size - selected.file.size).abs() >= 1 << 20 && !_doesNotPlay(r.file));

  /// [selected] turned out damaged, or in a format this device cannot show:
  /// it leaves the list with its duplicates, and the next best is returned.
  VerifiedMovieResource? moveOnFrom(VerifiedMovieResource selected) {
    if (_disposed) return null;
    _unplayable.add(selected.file);
    searchTrace('movieBroken', {'sessionId': id, 'size': selected.file.size});
    resources.removeWhere((r) => _doesNotPlay(r.file));
    _manualSelection = null;
    defaultResource = resources.isEmpty ? null : resources.reduce(
        (best, candidate) => compare(candidate, best) > 0 ? candidate : best);
    locked = defaultResource?.qualification.goodEnough == true ||
        defaultResource?.userConfirmed == true;
    _changed();
    return defaultResource;
  }

  void moreResources() => PlaybackPriority.shared.inBackground(_moreResources);

  void _moreResources({bool retryKnownShares = true}) {
    if (_disposed || playing || deepLoading) return;
    _archiveDeepExpanded = true;
    if (_deep != null) lifetime.detach(_deep!.cancel);
    _deep?.cancel();
    _deep = Cancellation();
    _deepAttempt++;
    _deepRetained = 0;
    _deepInspected = 0;
    _deepBaseline = resources.length + suspected.length;
    if (retryKnownShares)
      _seen.removeWhere((share) =>
          !resources.any((r) => r.file.share.shareId == share) &&
          !suspected.any((r) => r.file.share.shareId == share) &&
          !_queue.any((c) => c.shareId == share) &&
          !_activeShares.contains(share));
    lifetime.attach(_deep!.cancel);
    deepLoading = true;
    _changed();
    final generation = _generation;
    searchTrace('movieDeepStart',
        {'sessionId': id, 'budgetMs': 25000, 'existing': resources.length});
    final timer = Timer(const Duration(seconds: 25), () {
      _deep?.cancel();
      deepLoading = false;
      searchTrace('movieDeepDeadline',
          {'sessionId': id, 'resources': resources.length});
      _changed();
    });
    _deep!.attach(timer.cancel);
    for (final spec in FrozenMovieSources.specs.where((s) => s.deep)) {
      _providersPending++;
      unawaited(_search(spec, _deep!, generation));
    }
  }

  void refreshVerifiedMedia(
      VerifiedMovieResource resource, ResolvedMedia media) {
    if (_disposed ||
        lifetime.cancelled ||
        media.file.identity.id != resource.file.identity.id) return;
    final index = resources
        .indexWhere((r) => r.file.identity.id == resource.file.identity.id);
    if (index < 0) return;
    final refreshed = VerifiedMovieResource(
        resource.file, resource.qualification, media,
        userConfirmed: resource.userConfirmed);
    resources[index] = refreshed;
    if (defaultResource?.file.identity.id == resource.file.identity.id)
      defaultResource = refreshed;
    _changed();
  }

  void select(VerifiedMovieResource resource) {
    defaultResource = resource;
    _manualSelection = resource.file.identity.id;
    locked = true;
    _changed();
  }

  void _extendBackgroundBudget() {
    /* Discovery owns a separate bounded lifetime. */
  }
  Qualification _qualify(ShareFile file, List<ShareFile> siblings) =>
      ProvenanceQualification.qualify(movie, file, siblings,
          corroboratingDurations: resources
              .where((r) => !r.userConfirmed)
              .map((r) => r.file.duration));
  void _reconsiderSuspected() {
    if (_disposed) return;
    for (final (file, _, siblings) in _evidence.values) {
      final q = _qualify(file, siblings);
      final state = CandidateQualification.classify(movie, file, siblings, q,
          confirmedDurations: resources
              .where((r) => !r.userConfirmed)
              .map((r) => r.file.duration));
      final index =
          suspected.indexWhere((r) => r.file.identity.id == file.identity.id);
      final verified =
          resources.any((r) => r.file.identity.id == file.identity.id);
      if (state == CandidateDisposition.confirmed &&
          !file.accountOwned &&
          !verified &&
          _background?.cancelled == false &&
          !_activeShares.contains(file.share.shareId) &&
          !_queue.any((c) => c.shareId == file.share.shareId) &&
          _promotedShares.add(file.share.shareId)) {
        _candidateStages[file.share.shareId] = _background!;
        _candidatePriority[file.share.shareId] = 1;
        _queue.add(file.share);
        scheduleMicrotask(() => _pump(_generation));
      }
      if ((state == CandidateDisposition.suspected ||
              state == CandidateDisposition.confirmed) &&
          !verified) {
        if (index < 0)
          suspected.add(SuspectedMovieResource(file, q));
        else
          suspected[index] = SuspectedMovieResource(file, q);
      } else if (index >= 0) suspected.removeAt(index);
    }
    suspected.sort((a, b) =>
        b.qualification.qualityScore.compareTo(a.qualification.qualityScore));
    _changed();
  }

  /// Read-only projection of evidence already acquired by the existing budget.
  /// Never feeds _queue, _reconsiderSuspected, signing or default selection.
  List<SuspectedMovieResource> candidatesForDisplay(CandidateDisplayPreset preset) {
    if (preset == CandidateDisplayPreset.standard) return displayedSuspected;
    final rows = <SuspectedMovieResource>[];
    for (final (file, _, siblings) in _evidence.values) {
      final q = _qualify(file, siblings);
      final state = MovieCandidateDisplayPolicy.classify(movie,file,siblings,q,preset,
          confirmedDurations: resources.where((r)=>!r.userConfirmed).map((r)=>r.file.duration));
      if(state == CandidateDisposition.rejected || resources.any((r)=>r.file.sameLogicalRelease(file)) ||
          rows.any((r)=>r.file.sameLogicalRelease(file))) continue;
      rows.add(SuspectedMovieResource(file,q));
    }
    rows.sort((a,b)=>b.qualification.qualityScore.compareTo(a.qualification.qualityScore));
    return rows;
  }

  Future<VerifiedMovieResource> selectSuspected(
      SuspectedMovieResource candidate,
      {Cancellation? cancellation, CandidateDisplayPreset displayPreset = CandidateDisplayPreset.standard}) async {
    if (_disposed) throw const PlaybackFailure('CANCELLED');
    final token = Cancellation();
    lifetime.attach(token.cancel);
    _tokens.add(token);
    final timer = Timer(const Duration(seconds: 15), token.cancel);
    try {
      cancellation?.attach(token.cancel);
      final old = candidate.file;
      final files = await quark.listResource(old, token);
      final found = files.where((f) => f.id == old.id).firstOrNull;
      if (found == null) throw const PlaybackFailure('RESOURCE_GONE');
      final file = ShareFile(
          share: old.share,
          id: found.id,
          parentId: found.parentId,
          name: found.name,
          size: found.size,
          duration: found.duration,
          path: old.path,
          accountOwned: old.accountOwned,
          provenance: old.provenance,
          ancestorFids: old.ancestorFids);
      final q = _qualify(file, [...files, file]);
      if (MovieCandidateDisplayPolicy.classify(movie, file, [...files, file], q, displayPreset,
              confirmedDurations: resources
                  .where((r) => !r.userConfirmed)
                  .map((r) => r.file.duration)) ==
          CandidateDisposition.rejected)
        throw const PlaybackFailure('IDENTITY_CONFLICT');
      timer.cancel();
      final media = await PlaybackPriority.shared.readOnly(token,()=>readiness.prepare(quark,file,token));
      token.check();
      final resource =
          VerifiedMovieResource(file, q, media, userConfirmed: true);
      _manualSelection = file.identity.id;
      _publish(resource);
      defaultResource = resource;
      locked = true;
      _changed();
      searchTrace('movieUserConfirmed',
          {'sessionId': id, 'filename': file.name, 'strictMediaReady': true});
      return resource;
    } finally {
      timer.cancel();
      cancellation?.detach(token.cancel);
      lifetime.detach(token.cancel);
      _tokens.remove(token);
    }
  }

  void attachDiscovery(Cancellation token) {lifetime.attach(token.cancel);_tokens.add(token);}
  void detachDiscovery(Cancellation token) {lifetime.detach(token.cancel);_tokens.remove(token);}

  void setPlaying(bool value) {
    playing = value;
    if (value) {
      // Discovery owns separate tokens. Preserve lifetime for the selected playback VERIFY.
      _generation++;
      _fast?.cancel();_deep?.cancel();_background?.cancel();
      _deadline?.cancel();_backgroundDeadline?.cancel();_expiry?.cancel();
      for(final token in _tokens.toList()){token.cancel();}
      _tokens.clear();_queue.clear();_activeShares.clear();_activeProviders.clear();
      _active=0;_providersPending=0;_cachePending=false;_revalidating=false;
      loading=false;deepLoading=false;
      searchTrace('movieDiscoveryStopped',{'sessionId':id,'reason':'playback'});
    }
    _playbackWake?.cancel();
    _playStarted = value ? DateTime.now() : null;
    searchTrace('moviePlaybackOwnership', {'sessionId': id, 'playing': value});
    _changed();
    _pump(_generation);
  }

  @override
  void dispose() {
    searchTrace('movieSessionDispose',
        {'sessionId': id, 'active': _active, 'pending': _providersPending});
    _disposed = true;
    _generation++;
    _deadline?.cancel();
    _backgroundDeadline?.cancel();
    _expiry?.cancel();
    _playbackWake?.cancel();
    lifetime.cancel();
    for (final t in _tokens) {
      t.cancel();
    }
    _tokens.clear();
    _queue.clear();
    super.dispose();
  }
}
