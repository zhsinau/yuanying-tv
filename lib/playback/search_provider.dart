import 'playback_priority.dart';
import 'dart:convert';
import 'dart:async';
import 'search_trace.dart';
import 'package:pool/pool.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'pansou.dart';
import 'resource.dart';
import 'discovery_storage.dart';

part 'search_collection.dart';

class SearchQuery {
  final String keyword;
  final String? title, originalTitle, year, mediaType;
  final List<String> trustedAliases;
  const SearchQuery(this.keyword,
      {this.title, this.originalTitle, this.year, this.mediaType, this.trustedAliases=const []});
}

class SearchResource {
  final String title, providerId;
  final Uri shareUrl;
  final String password;
  final Map<String, dynamic>? sourceMetadata, rawMetadata;
  final DateTime? datetime;
  final String? sizeText;
  SearchResource(
      {required this.title,
      required this.shareUrl,
      required this.providerId,
      this.password = '',
      this.sourceMetadata,
      this.rawMetadata,
      this.datetime,
      this.sizeText}) {
    ResourceIdentity.shareIdFrom(shareUrl);
  }
  ShareCandidate get candidate => ShareCandidate(
      shareId: ResourceIdentity.shareIdFrom(shareUrl),
      name: title,
      password: password,
      source: providerId,
      sourceTime: datetime);
}

abstract class SearchDiscoveryEvidence {
  bool get discoveryIncomplete;
}

abstract class SearchProvider {
  String get id;
  Future<List<SearchResource>> search(SearchQuery query,
      {Cancellation? cancellation});
}

class SearchSource {
  final String id, label, kind, baseUrl;
  final bool enabled, builtIn;
  const SearchSource(this.id, this.label, this.baseUrl,
      {this.kind = 'pansou', this.enabled = true, this.builtIn = false});
  SearchSource copy({String? baseUrl, bool? enabled}) =>
      SearchSource(id, label, baseUrl ?? this.baseUrl,
          kind: kind, enabled: enabled ?? this.enabled, builtIn: builtIn);
  Map<String, dynamic> toJson() => {
        'id': id,
        'label': label,
        'baseUrl': baseUrl,
        'kind': kind,
        'enabled': enabled,
        'builtIn': builtIn
      };
  // Legacy PanSou chain: smart preparation and movies use FrozenMovieSources.
  // Kept only for MovieResolver; no longer shown in Settings.
  static List<SearchSource> get defaults => const [];
  static List<SearchSource> load(SharedPreferences prefs) {
    try {
      final value = prefs.getString('search.sources.v2');
      if (value == null) return defaults;
      return (jsonDecode(value) as List)
          .map((v) => SearchSource(v['id'], v['label'], v['baseUrl'],
              kind: v['kind'], enabled: v['enabled'], builtIn: v['builtIn']))
          .toList();
    } catch (_) {
      return defaults;
    }
  }
}

class SearchProviderHealth {
  DateTime? lastSuccessAt, lastFailureAt;
  int consecutiveFailures = 0;
}

/// One ordered chain serves movies, availability and plain resource search.
/// Acceptance happens after Quark inspection, never after candidate counting.
class SearchProviderChain implements SearchProvider {
  final List<SearchProvider> providers;
  final ResourceDiscoveryStorage? storage;
  final Duration stagger,
      searchTimeout,
      collectionTimeout,
      inspectionTimeout,
      settleAfterFirst,
      queryStagger;
  final health = <String, SearchProviderHealth>{};
  final _inspectionBudget = Pool(6);
  final _sourceBudgets = <String, Pool>{};
  final _searchBudgets = <String, Pool>{};

  Future<T> _searchCandidate<T>(
          String source, Cancellation token, Future<T> Function() operation) =>
      _searchBudgets.putIfAbsent(source, () => Pool(2)).withResource(() {
        token.check();
        return operation();
      });

  // Shared by alias collection and cached movie-folder revalidation. A cache
  // hedge must not quietly turn six Quark inspections into eight or twelve.
  Future<T> inspectCandidate<T>(
          String source, Cancellation token, Future<T> Function() operation) =>
      _sourceBudgets
          .putIfAbsent(source, () => Pool(2))
          .withResource(() => _inspectionBudget.withResource(() {
                token.check();
                return operation();
              }));
  SearchProviderChain(this.providers,
      {this.storage,
      this.stagger = const Duration(seconds: 2),
      this.searchTimeout = const Duration(seconds: 6),
      // This is the emergency bound for discovery, not a provider wait.
      // Late fallback candidates need their own token/directory round trips.
      // Providers still start at 0/2/4s and individually stop after 6s;
      // useful results finish immediately, or after a short ranking window.
      this.collectionTimeout = const Duration(seconds: 30),
      this.inspectionTimeout = const Duration(seconds: 12),
      this.settleAfterFirst = const Duration(milliseconds: 500),
      this.queryStagger = const Duration(seconds: 1)});
  static String upstreamFamily(String id) => const ['pansou','pansou1','pansou2'].contains(id)?'pansou-engine':id;
  /// Discovery only: preserve source failures separately from genuine empty results.
  Future<List<SearchResource>> discover(SearchQuery query, Cancellation token,
      {void Function(String,String)? onSource,
      void Function(String,List<SearchResource>)? onRows}) async {
    final found=<String,SearchResource>{};
    await Future.wait(providers.map((provider) async {
      searchTrace('discoverySource',{'provider':provider.id,'event':'start'});
      final child=Cancellation();void abort()=>child.cancel();token.attach(abort);
      try {
        var bounded=false;
        final result=Completer<List<SearchResource>>();
        void stop(){if(!result.isCompleted)result.completeError(const PlaybackFailure('CANCELLED'));}
        child.attach(stop);
        final deadline=PlaybackPriority.shared.deadline(searchTimeout,(){
          if(!result.isCompleted)result.completeError(const PlaybackFailure('NETWORK_TIMEOUT'));
          child.cancel();
        });
        List<SearchResource> rows;
        try {
          PlaybackPriority.shared.withDeadline(deadline,()=>_searchCandidate(provider.id,child,()=>provider.search(query,cancellation:child))).then((value){
            if(!result.isCompleted)result.complete(value);
          },onError:(Object error,StackTrace stack){if(!result.isCompleted)result.completeError(error,stack);});
          rows=await result.future;
        } finally {deadline.cancel();child.detach(stop);}
        token.check();
        for(final row in rows){
          final key=ResourceIdentity.shareIdFrom(row.shareUrl);
          if(found.containsKey(key))continue;
          if(found.length>=512){bounded=true;break;}
          found[key]=row;
        }
        // Callers may start inspecting a fast source before slow ones finish.
        onRows?.call(provider.id,rows);
        onSource?.call(provider.id,(bounded || provider is SearchDiscoveryEvidence && (provider as SearchDiscoveryEvidence).discoveryIncomplete)?'bounded_partial':rows.isEmpty?'empty':'discovered');
      } catch(e) {token.check();onSource?.call(provider.id,e is PlaybackFailure && ['RATE_LIMITED','SOURCE_COOLDOWN'].contains(e.kind)||e.toString().contains('429')?'rate_limited':'temporary');}finally{token.detach(abort);child.cancel();}
    }));
    token.check();return found.values.toList();
  }
  @override
  String get id => 'chain';
  Future<List<SearchResource>> collect(SearchQuery query,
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
          double Function(SearchResource)? candidatePriority}) =>
      providers.isEmpty
          ? Future.error(const PlaybackFailure('NO_SOURCE'))
          : _collect(query,
          accept: accept,
          satisfied: satisfied,
          enough: enough,
          exhaustive: exhaustive, liveOnly: liveOnly, discoveryTimeout: discoveryTimeout,
          onDiscovered: onDiscovered, onInspection: onInspection, onAccepted: onAccepted,
          cancellation: cancellation,
          alternatives: alternatives,
          candidatePriority: candidatePriority);

  @override
  Future<List<SearchResource>> search(SearchQuery query,
          {Cancellation? cancellation}) =>
      _collect(query,
          accept: (_, __) async => true,
          enough: 40,
          rememberInspection: false,
          cancellation: cancellation);
}
