import 'network_health.dart';
import 'dead_share_registry.dart';
import 'source_health.dart';
import 'playback_priority.dart';
import 'serial_content_identity.dart';
import 'serial_archive_attempts.dart';
import 'episode_binding.dart';
import 'smart_preparation_service.dart';
import 'serial_transfer_batch.dart';
import 'serial_mp3_eligibility.dart';
import 'manual_resource_sources.dart';
import 'quark_workspace.dart';
import '../providers/watchlist.dart';
import 'context_qualification.dart';
import 'dart:convert';
import 'dart:math' as math;
import 'search_provider.dart';
import 'resource_health.dart';
import 'playback_diagnostic.dart';
import 'playback_diagnostic_export.dart';
import 'dart:async';
import 'dart:io';
import 'package:flauncher/playback/quiet_moment.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../models/content_item.dart';
import 'pansou.dart';
import 'resource.dart';
import 'quark_resolver.dart';
import 'local_range_proxy.dart';
import 'movie_watch_state.dart';
import 'playback_end.dart';
import 'serial_progress.dart';
import 'discovery_storage.dart';
import 'movie_resolver.dart';
import 'recent_releases.dart';
import 'search_trace.dart';
import 'movie_session.dart';
import 'frozen_movie_sources.dart';
import 'pooled_transport.dart';
import 'media_readiness.dart';

class PlaybackController extends ChangeNotifier with WidgetsBindingObserver {
  final smartPreparations = <String,SmartPreparationService>{};
  final _smartSessions = <String,(SmartPreparationService,int)>{};
  final _smartPlaybackMedia=<String,String>{};
  bool smartMediaPlaying(String identity)=>_smartPlaybackMedia.containsValue(identity);
  final serialTransfers = <String, SerialTransferBatch>{};
  Timer? _smartTrimTimer;
  static const retainedIdleWorks=4;
  /// Reading a saved series back takes a while on a TV; it waits for a pause.
  final quiet=QuietMoment();
  void scheduleSmartTrim() {
    if(_disposed || _smartTrimTimer!=null)return;
    _smartTrimTimer=Timer(Duration.zero,() { _smartTrimTimer=null; trimSmartPreparations(); });
  }
  void trimSmartPreparations() {
    if(_disposed)return;
    final idle=smartPreparations.entries.where((e)=>e.value.safeIdle).toList();
    for(final e in idle.take((idle.length-retainedIdleWorks).clamp(0,idle.length))) {
      if(!e.value.safeIdle)continue;
      smartPreparations.remove(e.key);
      final job=serialTransfers[e.key];
      if(job!=null && !job.running){serialTransfers.remove(e.key);job.dispose();}
      e.value.releaseIdle();
    }
  }

  /// Set by the page right before [play]: the player offers a next episode.
  bool hasNextEpisode = false;
  /// For the next playback only: another copy can take over from a broken file,
  /// and a line the player shows when it opens.
  bool canSwitchBroken = false;
  String? playerNotice;
  bool _broken = false;
  /// What this device cannot play in the last broken file; null when the file is damaged.
  String? brokenFormat;
  /// Whether the last playback ended because its file is broken, once.
  bool takeBroken() {
    final broken = _broken;
    _broken = false;
    return broken;
  }
  PlaybackEnd? _playbackEnd;
  /// How the last playback ended, once; null when it was left early or failed.
  PlaybackEnd? takePlaybackEnd() {
    final end = _playbackEnd;
    _playbackEnd = null;
    return end;
  }
  ConfirmedSerialPlayback? _confirmedSerialPlayback;
  ConfirmedSerialPlayback? get confirmedSerialPlayback=>_confirmedSerialPlayback;
  PlaybackDiagnostic? _playbackLog;
  PlaybackDiagnosticExport? _diagnosticExport;
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) _watchProbe?.cancel();
  }

  static const platform = MethodChannel('ltv/playback');
  final SharedPreferences preferences;
  final WatchlistStore? watchlist;
  Timer? _watchTimer;
  Timer? _smartRestoreTimer;
  Cancellation? _watchProbe;
  DateTime? _watchCooldown;
  bool get _backgroundIdle =>
      !_disposed &&
      _movieSession == null &&
      _proxy?.current == null &&
      _nuvioSession == null &&
      !serialTransfers.values.any((batch)=>batch.running) &&
      _resolving == null &&
      WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed;
  Future<void>? _cleanup;
  /// A save the viewer waits for goes before the cleanup, which would refuse it.
  Future<void> stopCleanup() async {
    final running = _cleanup;
    if (running == null) return;
    _watchProbe?.cancel();
    try { await running; } catch (_) {}
  }
  Future<void> _checkOneWanted() async {
    if (!_backgroundIdle ||
        _watchProbe != null ||
        _watchCooldown?.isAfter(DateTime.now()) == true ||
        movieSources.hasCooldown) return;
    final movie = watchlist?.nextDue(DateTime.now());
    if (movie == null) {
      final cleanup = Cancellation();
      _watchProbe = cleanup;
      final limit = Timer(const Duration(seconds: 8), cleanup.cancel);
      try {
        if (await quark.loggedIn())
          await (_cleanup = SerialArchiveAttempts.withLocalMaintenance(()=>QuarkWorkspace(quark, discoveryStorage).collectOne(cleanup)));
      } catch (_) {
      } finally {
        limit.cancel();
        _cleanup = null;
        if (identical(_watchProbe, cleanup)) _watchProbe = null;
      }
      return;
    }
    final token = Cancellation();
    _watchProbe = token;
    final timer = Timer(const Duration(seconds: 12), token.cancel);
    try {
      await ContextQualifier.load();
      var sourceCompleted = false;
      for (final spec
          in FrozenMovieSources.specs.where((s) => !s.deep).take(2)) {
        token.check();
        if (!_backgroundIdle) {
          token.cancel();
          return;
        }
        final shares = await movieSources.search(spec, movie, token,
            'watch:${WatchlistStore.key(movie)}:${DateTime.now().day}:${spec.id}');
        sourceCompleted = true;
        for (final share in shares.take(1)) {
          final files = await quark.inspectMovie(share, token, (_) => 0);
          token.check();
          for (final file in files.where((f) => f.isVideo)) {
            final q = ContextQualifier.qualify(movie, file, files);
            if (q.confirmed) {
              await watchlist!.checked(movie,
                  available: true,
                  quality: q.resolution == null ? '' : '${q.resolution}P');
              return;
            }
          }
        }
      }
      if (sourceCompleted) await watchlist!.checked(movie, available: false);
    } catch (e) {
      // Network/health failure is not successful empty availability; no save,
      // signing, Range, or archive task is reachable in this background path.
      _watchCooldown = DateTime.now().add(const Duration(hours: 1));
    } finally {
      timer.cancel();
      if (identical(_watchProbe, token)) _watchProbe = null;
    }
  }

  final SearchProvider? searchProvider;
  final MovieWatchStateStore watch;
  final QuarkShareResolver quark =
      QuarkShareResolver(transport: PooledJsonTransport(concurrency: 8));
  final FrozenMovieSources movieSources;
  final mediaReadiness = MediaReadiness();
  MovieSession? _movieSession;
  bool get canManuallyUnblockArchive => _movieSession == null;
  int _movieGeneration = 0;
  MovieSession openMovie(ContentItem item)=>_openMovie(item,true);
  MovieSession openMovieIdle(ContentItem item)=>_openMovie(item,false);
  MovieSession _openMovie(ContentItem item,bool start) {
    _watchProbe?.cancel();
    if (_movieSession?.movie.key == item.key) return _movieSession!;
    _movieSession?.dispose();
    final session = MovieSession('movie-${++_movieGeneration}', item, quark,
        movieSources, mediaReadiness, discoveryStorage);
    final release = releases.beginForeground();
    session.lifetime.attach(release);
    var publishedAvailability = false;
    session.addListener(() {
      if (!publishedAvailability &&
          session.resources.isNotEmpty &&
          watchlist != null) {
        publishedAvailability = true;
        final q = session.resources.first.qualification;
        unawaited(watchlist!.checked(session.movie,
            available: true,
            quality: q.resolution == null ? '' : '${q.resolution}P'));
      }
    });
    _movieSession = session;
    if(start)session.start();
    return session;
  }

  void leaveMovie(MovieSession session) {
    if (identical(_movieSession, session)) {
      _movieSession = null;
      session.dispose();
    }
  }

  final ResourceDiscoveryStorage discoveryStorage = ResourceDiscoveryStorage();
  late final RecentReleaseAvailabilityCache releases;
  LocalRangeProxy? _proxy;
  static const _nuvioBuild = bool.fromEnvironment('LTV_NUVIO_TEST');
  ResolvedMedia? _nuvioMedia;
  String? _nuvioSession;
  Cancellation? _nuvioRefreshToken;
  Future<ResolvedMedia>? _nuvioRefreshing;
  Map<String, dynamic> _nuvioSnapshot(ResolvedMedia media) => {
    'url': media.upstream.toString(), 'headers': media.headers,
    'identity': media.file.identity.id, 'size': media.file.size,
    'matroska': media.file.name.toLowerCase().endsWith('.mkv'),
  };
  Cancellation? _resolving;
  Future<void> _opening = Future.value();
  bool _disposed = false;
  PlaybackController(this.preferences, this.watch,
      {this.searchProvider, FrozenMovieSources? movieSources, this.watchlist})
      : movieSources = movieSources ?? FrozenMovieSources() {
    SourceHealthStore.shared = sourceHealth;
    WidgetsBinding.instance.addObserver(this);
    quiet.start();
    if (PlaybackDiagnosticExport.compiledEnabled) {
      _diagnosticExport = PlaybackDiagnosticExport(
          getApplicationSupportDirectory()
              .then((d) => Directory('${d.path}/playback-diagnostic-v1')),
          onReady: (port, capability) => searchTrace('diagnosticExportReady', {
                'port': port,
                'capability': capability,
                'lifetimeSeconds': 1800
              }));
      unawaited(_diagnosticExport!.start());
    }
    releases = RecentReleaseAvailabilityCache(discoveryStorage);
    // Restoring every saved series plan reads and decodes each one; the list
    // only grows with use. Let launcher startup and the first page settle first.
    // Pages restore their own work on demand, so nothing waits on this.
    _smartRestoreTimer = Timer(const Duration(seconds: 8), () {
      _smartRestoreTimer = null;
      unawaited(restoreSmartPreparationPlans());
    });
    _watchTimer = Timer.periodic(const Duration(minutes: 2), (_) {
      unawaited(_checkOneWanted());
    });
    platform.setMethodCallHandler((call) async {
      if (_nuvioBuild && call.method == 'nuvioRefresh') {
        final sid = (call.arguments as Map?)?['sessionId'];
        final old = _nuvioMedia;
        if (old == null || sid != _nuvioSession) throw PlatformException(code: 'SESSION_CLOSED');
        final refreshToken = _nuvioRefreshToken ??= Cancellation();
        final pendingRefresh = _nuvioRefreshing ??= old.refresh(refreshToken);
        try {
          final refreshed = await pendingRefresh;
          refreshToken.check();
          if (sid != _nuvioSession || refreshed.file.identity.id != old.file.identity.id ||
              refreshed.file.size != old.file.size || refreshed.file.size <= 0) {
            throw PlatformException(code: 'RENEWAL_IDENTITY_MISMATCH');
          }
          _nuvioMedia = refreshed;
          return _nuvioSnapshot(refreshed);
        } finally {
          if (identical(_nuvioRefreshing, pendingRefresh)) _nuvioRefreshing = null;
        }
      }

      if(call.method=='smartPreparationWatch' && call.arguments is Map){
        final row=Map<String,dynamic>.from(call.arguments as Map);
        final binding=_smartSessions[row['session']];
        searchTrace('smartWatchRoute',{'mapped':binding!=null,'activeMs':row['activeMs']});
        if(binding!=null && row['activeMs'] is num) {
          try {await binding.$1.onWatch('${row['session']}:${row['epoch']??'legacy'}',binding.$2,(row['activeMs'] as num).toInt(),file:_smartPlaybackMedia[row['session']]);}
          catch(e){searchTrace('smartWatchPersistFailed',{'kind':e.runtimeType.toString()});}
        }
        return null;
      }
      if(call.method=='networkRestored'){ NetworkHealth.shared.notifyRestored(); return null; }
      if(call.method=='playbackPriority' && call.arguments is Map){
        final row=Map<String,dynamic>.from(call.arguments as Map);
        if(row['session']==_nuvioSession && _nuvioSession!=null)
          PlaybackPriority.shared.observe(ready:row['ready']==true,
            bufferedMs:(row['bufferedMs'] as num?)?.toInt()??0,disrupted:row['disrupted']==true,paused:row['paused']==true,terminal:row['terminal']==true);
        return null;
      }
      if (call.method == 'playbackObservation' && call.arguments is Map) {
        final row = Map<String, dynamic>.from(call.arguments as Map);
        final event = row.remove('event');
        if (const [
          'native_player_handoff',
          'native_player_unavailable',
          'native_activity_return',
          'native_release_requested',
          'native_initialization_failed'
        ].contains(event)) {
          _playbackLog?.record(event as String, row);
        }
      }

      if (call.method == 'abortPlayback' &&
          call.arguments == _proxy?.current?.id) await _close();
    });
  }
  /// Saved series/variety plans of the signed-in account, restored one by one
  /// (for the background follow-up check). Memory is trimmed after each.
  Stream<(String, SmartPreparationService)> savedSmartPlans() async* {
    final index=jsonDecode(preferences.getString('smart.prepare.index')??'{}') as Map;
    if(index.isEmpty)return;
    final account=await quark.workspaceAccount();if(account==null||_disposed)return;
    for(final row in index.values.whereType<Map>().toList()) {
      if(row['account']!=account||_disposed)continue;
      try {
        final incoming=ContentItem.fromJson(Map<String,dynamic>.from(row['content']));
        if(incoming.contentType=='movie')continue;
        final profile=row['profile'] as String;
        final content=resolveBoundSerialContent(incoming,EpisodeBindingStore(preferences,profile:profile),watch);
        final key='$profile:${content.key}';
        await quiet.wait();
        if(_disposed)return;
        final smart=smartPreparations.putIfAbsent(key,()=>SmartPreparationService(this,content,EpisodeBindingStore(preferences,profile:profile)));
        await smart.restore();
        yield (key, smart);
      } catch(e) {searchTrace('followUpRestoreWarning',{'type':e.runtimeType.toString()});}
      finally {trimSmartPreparations();}
    }
  }
  /// Reads the plans that stay in memory anyway ahead of their page being
  /// opened, one at a time and only while nobody is using the remote.
  Future<void> restoreSmartPreparationPlans() async {
    try {
      final index=jsonDecode(preferences.getString('smart.prepare.index')??'{}') as Map;
      if(index.isEmpty)return;
      final account=await quark.workspaceAccount();if(account==null||_disposed)return;
      final plans=<String,(ContentItem,String)>{};
      for(final row in index.values.whereType<Map>()) {
        if(row['account']!=account)continue;
        final incoming=ContentItem.fromJson(Map<String,dynamic>.from(row['content']));
        // Movies use the sealed 9016 flow; never resume obsolete smart movie plans.
        if(incoming.contentType=='movie')continue;
        final profile=row['profile'] as String;
        final content=resolveBoundSerialContent(incoming,EpisodeBindingStore(preferences,profile:profile),watch);
        plans['$profile:${content.key}']=(content,profile);
      }
      for(final e in plans.entries.skip(math.max(0,plans.length-retainedIdleWorks))) {
        await quiet.wait();
        if(_disposed)return;
        final (content,profile)=e.value;
        final smart=smartPreparations.putIfAbsent(e.key,()=>SmartPreparationService(this,content,EpisodeBindingStore(preferences,profile:profile)));
        await smart.restore();
        trimSmartPreparations();
      }
    } catch(e) {searchTrace('smartPlanRestoreWarning',{'type':e.runtimeType.toString()});}
  }
  List<SearchSource> get sources => SearchSource.load(preferences);
  SearchProviderChain? _searchChain;
  SearchProviderChain get pansou => _searchChain ??= SearchProviderChain(
      searchProvider != null
          ? [searchProvider!]
          : sources
              .where((s) => s.enabled && s.kind == 'pansou')
              .map<SearchProvider>((s) =>
                  PanSouClient(id: s.id, endpoint: Uri.parse(s.baseUrl)))
              .toList(),
      storage: discoveryStorage);
  late final deadShares = DeadShareRegistry(preferences);
  late final sourceHealth = SourceHealthStore(preferences);
  final _manualSources = FrozenMovieSources();
  final _movieManualSources = FrozenMovieSources();
  SearchProviderChain? _manualChain, _movieManualChain;
  String? _chainSources;
  SearchProviderChain get manualResourceSearch {
    _followSources();
    return _manualChain ??= _manual(_manualSources);
  }
  SearchProviderChain get movieManualResourceSearch {
    _followSources();
    return _movieManualChain ??= _manual(_movieManualSources);
  }
  /// A source added or removed in Settings takes effect at the next search.
  void _followSources() {
    final now = FrozenMovieSources.specs.map((s) => s.id).join(',');
    if (now == _chainSources) return;
    _chainSources = now;
    _manualChain = _movieManualChain = null;
  }
  SearchProviderChain _manual(FrozenMovieSources from) => SearchProviderChain(
      searchProvider != null
          ? [searchProvider!]
          : [
              for (final spec
                  in FrozenMovieSources.specs.where((s) => !s.deep))
                ManualResourceProvider(from, spec),
            ],
      storage: discoveryStorage,
      stagger: const Duration(milliseconds: 500),
      searchTimeout: const Duration(seconds: 10),
      collectionTimeout: const Duration(seconds: 35));
  MovieResolver resolver() => MovieResolver(pansou, quark, discoveryStorage,
      beginForeground: releases.beginForeground);
  int get workers => preferences.getInt('playback.workers') ?? 16;
  static const officialPlayer = 'com.brouken.player';
  static const experimentalPlayer = 'com.leanbitlab.justplayer.ltv';
  String get playerPackage => preferences.getString('playback.playerPackage') ?? officialPlayer;
  Future<void> setPlayerPackage(String value) async {
    if (![officialPlayer, experimentalPlayer].contains(value)) throw ArgumentError('Invalid player');
    await preferences.setString('playback.playerPackage', value);
    notifyListeners();
  }
  int get cacheBytes =>
      (preferences.getInt('playback.cacheMB') ?? 1024) * 1024 * 1024;

  Future<void> setWorkers(int? value) async {
    if (value != null && ![8, 16, 24, 32].contains(value))
      throw ArgumentError('Invalid workers');
    if (value == null) {
      await preferences.remove('playback.workers');
    } else {
      await preferences.setInt('playback.workers', value);
    }
    notifyListeners();
  }

  Future<void> setCacheMB(int? value) async {
    if (value != null && ![256, 512, 1024, 2048].contains(value))
      throw ArgumentError('Invalid cache size');
    if (value == null) {
      await preferences.remove('playback.cacheMB');
    } else {
      await preferences.setInt('playback.cacheMB', value);
    }
    notifyListeners();
  }

  Future<LocalRangeProxy> _localProxy() async {
    if (_proxy != null) return _proxy!;
    final temp = await getTemporaryDirectory(),
        root = await Directory('${temp.path}/playback-sessions-v2')
            .create(recursive: true);
    // Abrupt process death cannot run finally. Remove only this service's orphan
    // bytes on its next startup, never metadata or discovery evidence.
    await for (final child in root.list(followLinks: false)) {
      if (child is Directory &&
          RegExp(r'^[a-f0-9]{48}$')
              .hasMatch(child.path.split(Platform.pathSeparator).last))
        await child.delete(recursive: true);
    }
    _playbackLog ??= PlaybackDiagnostic(getApplicationSupportDirectory()
        .then((d) => Directory('${d.path}/playback-diagnostic-v1')));
    return _proxy = LocalRangeProxy(root, log: _playbackLog);
  }

  /// Made without any Chinese-speaking place. Unknown is not foreign.
  @visibleForTesting
  static bool foreignWork(List<String> countries) => countries.isNotEmpty &&
      !countries.any(RegExp('中国|大陆|香港|台湾|澳门|china|hong ?kong|taiwan|macau|^(cn|hk|tw|mo)\$', caseSensitive: false).hasMatch);

  Future<void> play(ShareFile file,{ContentItem? movie,String? profileId,
      ResolvedMedia? preparedMedia,SerialProgressContext? serialProgress}) =>
    PlaybackPriority.shared.user(()=>_playWithPriority(file,movie:movie,profileId:profileId,
      preparedMedia:preparedMedia,serialProgress:serialProgress));
  Future<void> _playWithPriority(ShareFile file,
      {ContentItem? movie,
      String? profileId,
      ResolvedMedia? preparedMedia,
      SerialProgressContext? serialProgress}) async {
    _playbackEnd = null;
    final hasNext = hasNextEpisode && serialProgress != null;
    hasNextEpisode = false;
    final canSwitch = canSwitchBroken, notice = playerNotice;
    canSwitchBroken = false;
    playerNotice = null;
    _broken = false;
    final serialRevision = serialProgress == null ? null : watch.serialRevision(serialProgress);
    final continueItem=serialProgress?.item ?? movie;
    final continueProfile=serialProgress?.profile ?? profileId;
    int? continueRevision;
    if(continueItem!=null && continueProfile!=null) {
      try {continueRevision=await watch.beginContinuePlayback(continueProfile,continueItem);} catch(_) {continueRevision=null;}
    }
    final elapsed = Stopwatch()..start();
    if (_disposed) throw const PlaybackFailure('CANCELLED');
    int? serialProgramRevision;
    if(serialProgress != null) {
      try {serialProgramRevision=await watch.beginSerialPlayback(serialProgress);}
      catch(_) {serialProgramRevision=-1;}
    }
    _watchProbe?.cancel();
    final ownedScope = file.provenance?.scopeFid;
    if (file.accountOwned && ownedScope != null)
      await QuarkWorkspace(quark, discoveryStorage)
          .touch(ownedScope, 'PLAYING');
    final releaseForeground = releases.beginForeground();
    _resolving?.cancel();
    final token = Cancellation();
    _resolving = token;
    final ready = Completer<(String, Uri)>();
    _opening = _opening.catchError((Object _) {}).then((_) async {
      try {
        await _close(cancelResolve: false);
        token.check();
        final media = preparedMedia ?? await mediaReadiness.prepare(quark, file, token);
        searchTrace(
            'downloadResolveReady', {'elapsedMs': elapsed.elapsedMilliseconds});
        token.check();
        if (_nuvioBuild) {
          if (media.file.size <= 0) throw const PlaybackFailure('FILE_SIZE_UNKNOWN');
          final random = math.Random.secure();
          final id = List.generate(24, (_) => random.nextInt(256).toRadixString(16).padLeft(2, '0')).join();
          _nuvioSession = id;
          _nuvioMedia = media;
          _nuvioRefreshToken = Cancellation();
          _playbackLog ??= PlaybackDiagnostic(getApplicationSupportDirectory()
              .then((d) => Directory('${d.path}/playback-diagnostic-v1')));
          ready.complete((id, Uri(scheme:'ltvnuvio', host:'session', path:'/$id')));
        } else {
        final proxy = await _localProxy();
        token.check();
        final local =
            await proxy.open(media, workers: workers, cacheBytes: cacheBytes);
        token.check();
        final session = proxy.current!;
        ready.complete((session.id, local));
        }
      } catch (e, s) {
        ready.completeError(e, s);
      }
    });
    String? sessionId;
    try {
      final (id, url) = await ready.future;
      sessionId = id;
      final movieId =
          movie == null ? null : MovieWatchStateStore.movieId(movie);
      final state = movieId == null || profileId == null
          ? null
          : watch.getForMovie(profileId, movie!);
      if (movie != null)
        searchTrace('movieProgressRead', {
          'identityAvailable': movieId != null,
          'namespace': movieId == null
              ? 'none'
              : movieId.startsWith('douban:')
                  ? 'douban'
                  : 'tmdb',
          'work': movieId == null ? null : PlaybackDiagnostic.identity(movieId),
          'profile':
              profileId == null ? null : PlaybackDiagnostic.identity(profileId),
          'positionMs': state?.positionMs,
          'watched': state?.watched
        });
      final priorSerial=serialProgress==null?null:watch.getSerial(serialProgress);
      var resumeMs = serialProgress == null ? state?.resumeMs ?? 0 : priorSerial?.resumeMs ?? 0;
      final newDuration=(file.duration*1000).round();
      if(priorSerial!=null)resumeMs=mapSerialResume(resumeMs,priorSerial.durationMs,newDuration,
          changedMedia:priorSerial.lastResourceId!=file.identity.id);
      _playbackLog?.record('play_request', {
        'session': id,
        'media': PlaybackDiagnostic.identity(file.identity.id),
        'elapsedMs': elapsed.elapsedMilliseconds
      });
      _playbackLog?.record('player_launch', {
        'session': id,
        'media': PlaybackDiagnostic.identity(file.identity.id),
        'resumeMs': resumeMs
      });
      searchTrace('playerLaunch', {
        'player': 'just-player',
        'elapsedMs': elapsed.elapsedMilliseconds,
        'resume': resumeMs > 0
      });
      for(final smart in smartPreparations.values){
        if(smart.plan!=null && (smart.selectedMedia.values.any((f)=>f.identity.id==file.identity.id) ||
            smart.directPlays.containsKey(file.identity.id)))
          { _smartSessions[id]=(smart,smart.plan!.revision);_smartPlaybackMedia[id]=file.identity.id; }
      }
      final result =
          await platform.invokeMapMethod<String, dynamic>('playVideo', {
        'uri': url.toString(),
        'sessionId': id,
        'title': movie?.title ?? file.name,
        'position': resumeMs,
        'playerPackage': playerPackage,
        'hasNext': hasNext,
        'canSwitch': canSwitch,
        if (notice != null) 'notice': notice,
        if (continueItem != null) 'work': continueItem.key,
        'foreign': continueItem != null && foreignWork(continueItem.countries),
        if (_nuvioBuild && _nuvioMedia != null) 'nuvio': {..._nuvioSnapshot(_nuvioMedia!), 'durationMs': (file.duration * 1000).round()},
      });
      // Returned URI must map to the captured session/profile, never current UI.
      final completed = result?['uri'] == url.toString() &&
          result?['completed'] == true;
      if (completed) _playbackEnd = PlaybackEnd.of(result!);
      _broken = result?['uri'] == url.toString() && result?['broken'] == true;
      brokenFormat = _broken ? result!['brokenFormat'] as String? : null;
      final failure = _broken ? 'MEDIA_BROKEN' : !completed && _proxy?.current?.id == id
          ? _proxy?.current?.failureKind : null;
      _playbackLog?.record('player_return', {
        'session': id,
        'hasPosition': result?['position'] is num,
        'positionMs': result?['position'],
        'durationMs': result?['duration'],
        'completed': result?['completed'] == true,
        'reason':
            result?['uri'] == url.toString() && result?['completed'] == true
                ? 'COMPLETED'
                : result?['uri'] == url.toString() && result?['position'] is num
                    ? 'RECEIPT_RETURN'
                    : 'RETURN_CAUSE_UNKNOWN',
        'kind': failure ?? 'NONE'
      });
      final startup = _proxy?.current?.id == id
          ? _proxy!.current!.diagnostics
          : <String, dynamic>{};
      final firstRequest = startup['firstMediaRequestEpochMs'] as int?;
      final firstByte = startup['firstLocalByteEpochMs'] as int?;
      _playbackLog?.record('player_startup_summary', {
        'session': id,
        'reason': 'UNKNOWN',
        'kind': failure ?? 'NONE',
        'hasPosition': result?['position'] is num,
        'firstMediaRequested': firstRequest != null,
        'firstLocalByteDelivered': firstByte != null,
        if (firstRequest != null && firstByte != null)
          'firstMediaWaitMs': firstByte - firstRequest,
        'playerStateObservable': false,
      });
      searchTrace('playerResult', {
        'player': 'just-player',
        'hasPosition': result?['position'] is num,
        'positionMs': result?['position'],
        'durationMs': result?['duration'],
        'completed': result?['completed'] == true,
        'failure': failure
      });
      if(continueItem!=null && continueProfile!=null && failure==null && result?['uri']==url.toString() &&
          (result?['completed']==true || (result?['position'] is num && result?['duration'] is num &&
           (result!['position'] as num)>0 && (result['duration'] as num)>0 && (result['position'] as num)<=(result['duration'] as num)))) {
        try {await watch.acceptContinuePlayback(continueProfile,continueItem,continueRevision);} catch(_) {}
      }
      if (serialProgress != null &&
          result?['uri'] == url.toString() &&
          (result?['completed'] == true || (result?['position'] is num && result?['duration'] is num))) {
        try {
          await watch.applySerialReceipt(serialProgress,
              positionMs: result?['position'] is num ? (result!['position'] as num).toInt() : null,
              durationMs: result?['duration'] is num ? (result!['duration'] as num).toInt() : null,
              resourceId: file.identity.id, expectedRevision: serialRevision, expectedProgramRevision:serialProgramRevision,
              completed: completed, inferCompletion: failure == null);
          if(failure==null && (result?['completed']==true ||
              (result?['position'] is num && result?['duration'] is num &&
               (result!['position'] as num)>0 && (result['duration'] as num)>0 &&
               (result['position'] as num)<=(result['duration'] as num)))) {
            _confirmedSerialPlayback=ConfirmedSerialPlayback(serialProgress.key,file.identity.id);
          }
        } catch (_) {
          searchTrace('serialProgressSaveFailed', {'sessionId': id});
        }
      }
      if (result?['uri'] == url.toString() &&
          result?['completed'] == true &&
          failure == null &&
          movie != null &&
          profileId != null) {
        await ResourceHealthStore(discoveryStorage).success(file.identity.id);
        await watch.mark(profileId, movie, true, resourceId: file.identity.id);
      }
      if (result?['uri'] == url.toString() &&
          result?['position'] is num &&
          result?['duration'] is num &&
          movie != null &&
          profileId != null) {
        if (failure == null)
          await ResourceHealthStore(discoveryStorage).success(file.identity.id);
        await watch.record(
            profileId: profileId,
            item: movie,
            positionMs: (result!['position'] as num).toInt(),
            durationMs: (result['duration'] as num).toInt(),
            resourceId: file.identity.id, inferCompletion: failure == null);
        searchTrace('movieProgressSaved', {
          'identityAvailable': movieId != null,
          'namespace': movieId == null
              ? 'none'
              : movieId.startsWith('douban:')
                  ? 'douban'
                  : 'tmdb',
          'work': movieId == null ? null : PlaybackDiagnostic.identity(movieId),
          'profile': PlaybackDiagnostic.identity(profileId),
          'stored': movieId != null,
          'positionMs': watch.getForMovie(profileId, movie)?.positionMs,
          'watched': watch.getForMovie(profileId, movie)?.watched
        });
      }
      final smartBinding=_smartSessions[id];
      if(smartBinding!=null && result?['uri']==url.toString()) {
        try{await smartBinding.$1.playbackReturned(file.identity.id,smartBinding.$2,result?['completed']==true);}catch(e){searchTrace('smartReturnWarning',{'type':e.runtimeType.toString()});}
      }
      // A failed proxy request is not proof of why an external player returned.
      // Keep the request evidence; do not poison resource health on normal BACK
      // or a player exit whose internal cause was not supplied.
    } on PlatformException catch (e) {
      await ResourceHealthStore(discoveryStorage)
          .failure(file.identity.id, e.code);
      throw PlaybackFailure(e.code);
    } on PlaybackFailure catch (e) {
      await ResourceHealthStore(discoveryStorage)
          .failure(file.identity.id, e.kind);
      rethrow;
    } finally {
      try {
        if (sessionId != null) {
          try {
            final session = _proxy?.current;
            if (session?.id == sessionId) {
              await discoveryStorage.write('playback-last-diagnostic', {
                ...session!.diagnostics,
                'failureKind': session.failureKind,
                'recordedAt': DateTime.now().toIso8601String()
              }).catchError((Object _) {});
            }
            _playbackLog?.record('resource_release_requested', {'session':sessionId,'reason':'PLAY_CALL_FINALLY'});
            try{await _proxy?.closePlayback(sessionId);}catch(e){searchTrace('releaseWarning',{'stage':'proxy','type':e.runtimeType.toString()});}
          } finally {
            try { await platform.invokeMethod('closePlayback', {'sessionId': sessionId}); } catch (e) { searchTrace('releaseWarning', {'stage':'native','type':e.runtimeType.toString()}); }
            final smartBinding=_smartSessions.remove(sessionId);_smartPlaybackMedia.remove(sessionId);
            if(smartBinding!=null)unawaited(smartBinding.$1.afterPlayback(smartBinding.$2).catchError((Object _){}));
            if (_nuvioSession == sessionId) {
              _nuvioRefreshToken?.cancel(); _nuvioRefreshToken = null;
              _nuvioSession = null; _nuvioMedia = null; _nuvioRefreshing = null;
            }
            _playbackLog?.record('resource_release_complete', {'session':sessionId,'reason':'PLAY_CALL_FINALLY'});
          }
        }
      } finally {
        releaseForeground();
        if (identical(_resolving, token)) _resolving = null;
        if (file.accountOwned && ownedScope != null) {
          try { await QuarkWorkspace(quark, discoveryStorage).touch(ownedScope, 'IDLE'); }
          catch (e) { searchTrace('releaseWarning', {'stage':'workspace','type':e.runtimeType.toString()}); }
        }
      }
    }
  }

  Future<void> _close({bool cancelResolve = true}) async {
    _watchProbe?.cancel();
    if (cancelResolve) _resolving?.cancel();
    final id = _nuvioSession ?? _proxy?.current?.id;
    if (id != null) {
      _playbackLog?.record('resource_release_requested',
          {'session': id, 'reason': 'OWNER_CLOSE'});
      await _proxy?.closePlayback(id);
      await platform.invokeMethod('closePlayback', {'sessionId': id});
      if (id == _nuvioSession) {
        _nuvioRefreshToken?.cancel(); _nuvioRefreshToken = null;
        _nuvioSession = null; _nuvioMedia = null; _nuvioRefreshing = null;
      }
      _playbackLog?.record('resource_release_complete',
          {'session': id, 'reason': 'OWNER_CLOSE'});
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _smartTrimTimer?.cancel();
    unawaited(_diagnosticExport?.close() ?? Future<void>.value());
    WidgetsBinding.instance.removeObserver(this);
    _watchTimer?.cancel();
    _smartRestoreTimer?.cancel();
    quiet.dispose();
    _watchProbe?.cancel();
    _resolving?.cancel();
    releases.dispose();
    _movieSession?.dispose();
    _movieSession = null;
    movieSources.close();
    _manualSources.close();
    _movieManualSources.close();
    for(final smart in smartPreparations.values) smart.suspend();
    for(final batch in serialTransfers.values) batch.token.cancel();
    mediaReadiness.close();
    if (quark.transport is PooledJsonTransport)
      (quark.transport as PooledJsonTransport).close();
    unawaited(_close()
        .whenComplete(() => _proxy?.dispose())
        .whenComplete(() => _playbackLog?.close()));
    super.dispose();
  }
}
