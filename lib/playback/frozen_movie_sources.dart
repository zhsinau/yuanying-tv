import 'search_identity.dart';
import 'search_trace.dart';
import 'package:flutter/services.dart';
import '../models/content_item.dart';
import 'candidate_plausibility.dart';
import 'pansou.dart';
import 'pansou_servers.dart';
import 'pooled_transport.dart';
import 'resource.dart';
import 'context_qualification.dart';

class MovieSourceSpec {
  final String id;
  final int staggerMs, limit;
  final bool deep;

  /// A main source: more of its candidates are checked first, two at a time.
  final bool main;
  const MovieSourceSpec(this.id, this.staggerMs, this.limit,
      {this.deep = false, this.main = false});
}

/// One search as a [SearchSiteSource] sees it: what to look for, and where to
/// put what it finds.
class SiteSearch {
  final MovieSourceSpec spec;
  final ContentItem movie;
  final PooledJsonTransport client;
  final Cancellation token;

  /// Manual search: every candidate is kept, and more pages may be read.
  final bool manual;
  final found = <ShareCandidate>[];
  int rawResults = 0;

  /// The site had more than was read.
  bool incomplete = false;

  /// Set when the site asked to be left alone although rows were found.
  DateTime? cooldown;
  SiteSearch(this.spec, this.movie, this.client, this.token, this.manual);

  /// The title without its subtitle, which most indexes match better.
  String get keyword => movie.title.split(RegExp('[:：]')).first;

  void add(String label, String url, {String password = ''}) {
    try {
      final uri = Uri.parse(ContextQualifier.clean(url));
      found.add(ShareCandidate(
          shareId: ResourceIdentity.shareIdFrom(uri),
          name: ContextQualifier.clean(label),
          source: spec.id,
          password: uri.queryParameters['pwd'] ?? password));
    } catch (_) {/* Not a Quark share. */}
  }
}

/// A search source with a format of its own. The app has none: it searches the
/// PanSou servers the user entered. A build can register others through
/// [FrozenMovieSources.register] before the app starts.
abstract class SearchSiteSource {
  bool get fixedLengthJson => false;
  Future<void> search(SiteSearch request);

  /// For a source that keeps its own cache and choice of candidates: the whole
  /// answer, or null to use [search].
  Future<List<ShareCandidate>>? searchWhole(
          ContentItem movie, Cancellation token, {required bool manual}) => null;
  bool? get incomplete => null;
  DateTime? get cooldown => null;
  void close() {}
}

class FrozenMovieSources {
  static final panSou = PanSouServers();

  static List<MovieSourceSpec> Function() _extraSpecs = () => const [];
  static SearchSiteSource? Function(String id)? _create;
  static String? Function(String id) extraLabel = (_) => null;

  /// Adds sources with formats of their own. [create] runs once per id and
  /// instance of this class.
  static void register(List<MovieSourceSpec> Function() specs,
      SearchSiteSource? Function(String id)? create,
      {String? Function(String id)? label}) {
    _extraSpecs = specs;
    _create = create;
    extraLabel = label ?? (_) => null;
  }
  static bool get hasExtra => _extraSpecs().isNotEmpty;
  static List<MovieSourceSpec> get specs {
    final extra = _extraSpecs();
    // Without other sources, the PanSou servers are the main ones: asked at
    // once, and asked again in the deeper stage.
    final only = extra.isEmpty;
    final servers = panSou.addresses.map(PanSouServers.idOf);
    return [
      ...extra.where((s) => !s.deep),
      for (final id in servers) MovieSourceSpec(id, only ? 0 : 500, 2, main: only),
      ...extra.where((s) => s.deep),
      if (only)
        for (final id in servers) MovieSourceSpec(id, 0, 2, deep: true, main: true),
    ];
  }
  static bool isMain(String id) => specs.any((s) => s.id == id && s.main);

  /// Nothing to search with: the user has to enter a server first.
  static bool get unconfigured => !specs.any((s) => !s.deep);
  final _extra = <String, SearchSiteSource?>{};
  SearchSiteSource? _site(String id) =>
      _extra.putIfAbsent(id, () => _create?.call(id));
  final PooledJsonTransport Function(String)? transportFactory;
  final manualPageIncomplete=<String,bool>{};
  FrozenMovieSources({this.transportFactory});
  bool incomplete(String id) =>
      _site(id)?.incomplete ?? manualPageIncomplete[id] ?? false;
  final _clients = <String, PooledJsonTransport>{};
  final _cooldown = <String, DateTime>{};
  final _queries = <String, Set<String>>{};
  final _successfulOwners = <String>{};
  bool get hasCooldown => _cooldown.values.any((d) => d.isAfter(DateTime.now())) ||
      _extra.values.any((s) => s?.cooldown?.isAfter(DateTime.now()) == true);
  bool alreadySucceeded(String owner) => _successfulOwners.contains(owner);
  bool coolingDown(String provider) =>
      _cooldown[provider]?.isAfter(DateTime.now()) == true;
  Future<List<ShareCandidate>> search(MovieSourceSpec spec, ContentItem movie,
      Cancellation token, String sessionId) => _search(spec,movie,token,sessionId);
  Future<List<ShareCandidate>> searchManual(MovieSourceSpec spec, ContentItem movie,
      Cancellation token, String sessionId) => _search(spec,movie,token,sessionId,manualCandidates:true);
  Future<List<ShareCandidate>> _search(MovieSourceSpec spec, ContentItem movie,
      Cancellation token, String sessionId, {bool manualCandidates = false}) async {
    if (_site(spec.id) == null && panSou.address(spec.id) == null) {
      throw const PlaybackFailure('SOURCE_DISABLED');
    }
    final whole = _site(spec.id)?.searchWhole(movie, token, manual: manualCandidates);
    if (whole != null) return whole;
    if (_successfulOwners.contains(sessionId)) return [];
    if (coolingDown(spec.id)) throw const PlaybackFailure('SOURCE_COOLDOWN');
    final seenQueries = _queries.putIfAbsent(sessionId, () => {});
    if (_queries.length > 100) {
      final key = _queries.keys.first;
      _queries.remove(key);
      _successfulOwners.remove(key);
    }
    for (final query in SearchIdentity.queries(movie)) {
      if (!seenQueries.add(ContextQualifier.norm(query))) continue;
      token.check();
      searchTrace('movieAliasQuery', {
        'sessionId': sessionId,
        'provider': spec.id,
        'query': query,
        'primary': query == movie.title
      });
      final input = ContentItem.fromJson({
        ...movie.toJson(),
        'title': query,
        'trustedAliases': {movie.title, ...movie.trustedAliases}.toList()
      });
      try {
        final rows = await _searchOnce(spec, input, token, sessionId, manualCandidates: manualCandidates);
        if (rows.isNotEmpty) {
          _successfulOwners.add(sessionId);
          return rows;
        }
      } catch (e) {
        final limited = e is PlaybackFailure && e.kind == 'RATE_LIMITED' ||
            e is PlatformException && e.code == 'SOURCE_RATE_LIMITED';
        if (limited) {
          _cooldown[spec.id] = DateTime.now().add(const Duration(seconds: 60));
          throw const PlaybackFailure('RATE_LIMITED');
        }
        rethrow;
      }
    }
    return [];
  }

  Future<List<ShareCandidate>> _searchOnce(MovieSourceSpec spec,
      ContentItem movie, Cancellation token, String sessionId, {bool manualCandidates = false}) async {
    final extra = _site(spec.id);
    final client = _clients.putIfAbsent(spec.id, () => transportFactory?.call(spec.id) ??
        PooledJsonTransport(fixedLengthJson: extra?.fixedLengthJson ?? false));
    final request = SiteSearch(spec, movie, client, token, manualCandidates);
    if (extra != null) {
      await extra.search(request);
    } else {
      final rows = await PanSouApi.search(
          client, panSou.address(spec.id)!, request.keyword, cancellation: token);
      request.rawResults = rows.length;
      for (final row in rows) request.add(row.title, row.url, password: row.password);
    }
    if (request.cooldown != null) _cooldown[spec.id] = request.cooldown!;
    if (manualCandidates) manualPageIncomplete[spec.id] = request.incomplete;
    final found = request.found, rawResults = request.rawResults;
    token.check();
    searchTrace('movieRawCandidates', {
      'provider': spec.id,
      'query': movie.title,
      'rawResultCount': rawResults,
      'count': found.length,
      'rows': [
        for (final c in found)
          {'shareKey': searchShareKey(c.shareId), 'title': c.name}
      ]
    });
    if (spec.main && !manualCandidates) {
      return CandidatePlausibility.select(movie, found);
    }
    final seen = <String>{};
    final cs = found
        .where((c) => seen.add(c.shareId))
        .where((c) => manualCandidates ||
            ContextQualifier.titles(movie)
                .any((t) => ContextQualifier.titleMatch(t, c.name)) &&
            !ContextQualifier.extras.hasMatch(c.name))
        .toList();
    int rank(ShareCandidate c) {
      final ys = ContextQualifier.years(c.name)
        ..removeAll(
            ContextQualifier.years('${movie.title} ${movie.originalTitle}'));
      final year = int.tryParse(movie.year) ?? 0;
      return (ys.isNotEmpty && !ys.contains(year) ? -1000 : 0) +
          (ContextQualifier.titleMatch(movie.title, c.name) ? 100 : 0) +
          (ys.contains(year) ? 20 : 0) +
          (RegExp('2160|4K|UHD', caseSensitive: false).hasMatch(c.name)
              ? 5
              : 0) +
          (RegExp('REMUX|原盘', caseSensitive: false).hasMatch(c.name) ? 3 : 0);
    }

    cs.sort((a, b) => rank(b).compareTo(rank(a)));
    searchTrace('movieCandidatePool', {
      'query': movie.title,
      'provider': spec.id,
      'ranked': cs.length,
      'immediate': spec.limit,
      'retained': manualCandidates ? cs.length : cs.take(6).length
    });
    return manualCandidates ? cs : cs.take(6).toList();
  }

  void close() {
    for (final s in _extra.values) s?.close();
    for (final c in _clients.values) {
      c.close();
    }
    _clients.clear();
  }
}
