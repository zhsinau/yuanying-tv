import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../models/content_item.dart';
import '../playback/movie_watch_state.dart';

/// Intent is profile-local; discovery availability belongs to the movie.
class WatchlistStore extends ChangeNotifier {
  final SharedPreferences preferences;
  final MovieWatchStateStore watch;
  Map<String, dynamic> _data = {};
  Future<void> _writes = Future.value();
  WatchlistStore(this.preferences, this.watch) {
    try { _data = Map<String, dynamic>.from(jsonDecode(preferences.getString('watchlist.v243') ?? '{}')); } catch (_) {}
    watch.addListener(_watchChanged);
  }
  static String key(ContentItem movie) => movie.providerIds['tmdb'] != null ? 'tmdb:${movie.providerIds['tmdb']}' : movie.providerIds['douban'] != null ? 'douban:${movie.providerIds['douban']}' : '${movie.title}:${movie.year}';
  String _movieKey(ContentItem movie) {
    for (final entry in _movies.entries) {
      final raw = (entry.value as Map?)?['item'];
      if (raw is! Map) continue;
      final old = ContentItem.fromJson(Map<String,dynamic>.from(raw));
      if (movie.key == old.key || ['tmdb','douban'].any((p) => movie.providerIds[p] != null && movie.providerIds[p] == old.providerIds[p])) return entry.key;
    }
    return key(movie);
  }
  Map<String, dynamic> get _movies => Map<String, dynamic>.from(_data['movies'] ?? {});
  Map<String, dynamic> _profile(String owner) => Map<String, dynamic>.from((_data['profiles'] as Map? ?? {})[owner] ?? {});
  bool wanted(String owner, ContentItem movie) => _profile(owner)[_movieKey(movie)] == true && !watch.isWatched(owner, movie);
  bool available(ContentItem movie) => (_movies[_movieKey(movie)] as Map?)?['available'] == true;
  String quality(ContentItem movie) => '${(_movies[_movieKey(movie)] as Map?)?['quality'] ?? ''}';
  List<ContentItem> items(String owner) {
    final list = _movies.values.whereType<Map>().map((r) => ContentItem.fromJson(Map<String, dynamic>.from(r['item']))).where((m) => wanted(owner, m)).toList();
    list.sort((a,b) => (available(b) ? 1 : 0).compareTo(available(a) ? 1 : 0)); return list;
  }
  bool hasNew(String owner) => items(owner).any(available);
  Future<void> toggle(String owner, ContentItem movie) async {
    final profiles = Map<String, dynamic>.from(_data['profiles'] ?? {}), p = _profile(owner);
    p[_movieKey(movie)] = !wanted(owner, movie); profiles[owner] = p; _data['profiles'] = profiles;
    final movies = _movies; movies.putIfAbsent(_movieKey(movie), () => {'item': movie.toJson(), 'available': false}); _data['movies'] = movies;
    await _save(); notifyListeners();
  }
  ContentItem? nextDue(DateTime now) {
    for (final row in _movies.values.whereType<Map>()) {
      final movie = ContentItem.fromJson(Map<String, dynamic>.from(row['item']));
      if (row['available'] == true || !( (_data['profiles'] as Map? ?? {}).keys.any((p) => wanted('$p', movie)))) continue;
      final checked = DateTime.tryParse('${row['checkedAt']}');
      if (checked == null || now.difference(checked) >= const Duration(days: 1)) return movie;
    }
    return null;
  }
  Future<void> checked(ContentItem movie, {required bool available, String quality = '', bool attempted = true}) async {
    final movies = _movies, old = Map<String, dynamic>.from(movies[_movieKey(movie)] ?? {});
    old.addAll({'item': movie.toJson(), 'available': available, 'quality': quality});
    if (attempted) old['checkedAt'] = DateTime.now().toUtc().toIso8601String();
    movies[_movieKey(movie)] = old; _data['movies'] = movies; await _save(); notifyListeners();
  }
  void _watchChanged() { notifyListeners(); }
  Future<void> _save() { final snapshot = jsonEncode(_data); return _writes = _writes.catchError((Object _) {}).then((_) async { await preferences.setString('watchlist.v243', snapshot); }); }
  @override void dispose() { watch.removeListener(_watchChanged); super.dispose(); }
}
