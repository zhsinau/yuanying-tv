import 'dart:async';
import 'package:flutter/foundation.dart';
import '../models/content_item.dart';
import 'discovery_storage.dart';
import 'resource.dart';
import 'pansou.dart';

DateTime addCalendarMonths(DateTime date, int months) {
  final target = DateTime(date.year, date.month + months, 1);
  final last = DateTime(target.year, target.month + 1, 0).day;
  return DateTime(target.year, target.month, date.day.clamp(1, last));
}

enum Availability { unknown, notFound, retryPending, available, expired }

class ReleaseCandidate {
  final ContentItem item;
  final DateTime chinaReleaseDate;
  final Availability state;
  final DateTime? checkedAt;
  final String? evidenceResourceId;
  const ReleaseCandidate(this.item, this.chinaReleaseDate,
      {this.state = Availability.unknown,
      this.checkedAt,
      this.evidenceResourceId});
  bool expired(DateTime now) {final today=DateTime(now.year,now.month,now.day);return chinaReleaseDate.isBefore(addCalendarMonths(today,-6))||chinaReleaseDate.isAfter(today);}
  bool due(DateTime now) =>
      !expired(now) &&
      (checkedAt == null ||
          now.difference(checkedAt!) >= Duration(days: state==Availability.available?7:1));
  Map<String, dynamic> toJson() => {
        'item': item.toJson(),
        'chinaReleaseDate': chinaReleaseDate.toIso8601String(),
        'state': state.name,
        'checkedAt': checkedAt?.toIso8601String(),
        'evidenceResourceId': evidenceResourceId
      };
  factory ReleaseCandidate.fromJson(Map<String, dynamic> d) => ReleaseCandidate(
      ContentItem.fromJson(Map<String, dynamic>.from(d['item'])),
      DateTime.parse(d['chinaReleaseDate']),
      state: Availability.values.byName(d['state']),
      checkedAt: DateTime.tryParse(d['checkedAt'] ?? ''),
      evidenceResourceId: d['evidenceResourceId']);
}

/// Regional release eligibility is independent of resource discovery.
/// Resolver outages preserve previously confirmed cards and schedule retries.
class RecentReleaseAvailabilityCache extends ChangeNotifier {
  final ResourceDiscoveryStorage storage;
  final DateTime Function() clock;
  final _candidates = <String, ReleaseCandidate>{};
  final _checking = <String, Cancellation>{};
  Future<void> _writes = Future.value();
  bool _disposed = false;
  int _foregroundUsers = 0;
  Completer<void>? _resume;

  /// Foreground search/play owns network capacity. Cancellation is not a
  /// negative availability result; interrupted background checks resume later.
  VoidCallback beginForeground() {
    if (_disposed) return () {};
    _foregroundUsers++;
    _resume ??= Completer<void>();
    for (final token in _checking.values) {
      token.cancel();
    }
    var released = false;
    return () {
      if (released) return;
      released = true;
      if (--_foregroundUsers == 0) {
        final resume = _resume;
        _resume = null;
        resume?.complete();
      }
    };
  }

  RecentReleaseAvailabilityCache(this.storage, {DateTime Function()? clock})
      : clock = clock ?? DateTime.now;
  List<ContentItem> get items {
    final rows=_candidates.values.where((c)=>c.state==Availability.available&&!c.expired(clock())).toList();
    rows.sort((a,b){final recency=b.chinaReleaseDate.compareTo(a.chinaReleaseDate);
      return recency!=0?recency:(double.tryParse(b.item.popularity['heat']??'')??b.item.voteCount.toDouble())
        .compareTo(double.tryParse(a.item.popularity['heat']??'')??a.item.voteCount.toDouble());});
    return rows.map((c)=>c.item).toList();
  }
  Future<void> load() async {
    // Do not migrate preview-era availability without regional date provenance.
    final data = await storage.read('mainland-theatrical-releases-v3');
    if (_disposed) return;
    for (final d in (data?['candidates'] as List? ?? []).whereType<Map>()) {
      try {
        final c = ReleaseCandidate.fromJson(Map<String, dynamic>.from(d));
        _candidates[c.item.key] = c;
      } catch (_) {}
    }
    await expire();
    if (!_disposed) notifyListeners();
  }

  Future<void> mergeCandidates(List<ReleaseCandidate> candidates) async {
    for (final c in candidates) {
      if (c.item.contentType != 'movie'||c.expired(clock())||
          !['tmdb:CN:theatrical:earliest','douban:中国大陆:theatrical:earliest']
              .contains(c.item.popularity['chinaReleaseEvidence']))
        continue;
      final old = _candidates[c.item.key];
      _candidates[c.item.key] = old == null
          ? c
          : ReleaseCandidate(c.item, c.chinaReleaseDate,
              state: old.state,
              checkedAt: old.checkedAt,
              evidenceResourceId: old.evidenceResourceId);
    }
    await expire();
    await _save();
  }

  Future<void> expire() async {
    for (final c in List.of(_candidates.values)) {
      if (c.expired(clock()) && c.state != Availability.expired) {
        _checking.remove(c.item.key)?.cancel();
        _candidates[c.item.key] = ReleaseCandidate(c.item, c.chinaReleaseDate,
            state: Availability.expired,
            checkedAt: c.checkedAt,
            evidenceResourceId: c.evidenceResourceId);
      }
    }
  }

  Future<void> refresh(
      Future<ShareFile?> Function(ContentItem, Cancellation) check) async {
    for (final candidate in List.of(_candidates.values)) {
      while (!_disposed) {
        while (_resume != null) await _resume!.future;
        if (_disposed) return;
        if (!candidate.due(clock()) ||
            _checking.containsKey(candidate.item.key)) break;
        final token = Cancellation();
        _checking[candidate.item.key] = token;
        try {
          final file = await check(candidate.item, token);
          if (_disposed) return;
          if (token.cancelled) continue;
          if (candidate.expired(clock())) break;
          _candidates[candidate.item.key] = ReleaseCandidate(
              candidate.item, candidate.chinaReleaseDate,
              state:
                  file == null ? (candidate.state==Availability.available?Availability.available:Availability.notFound) : Availability.available,
              checkedAt: clock(),
              evidenceResourceId: file?.identity.id);
        } catch (_) {
          if (_disposed) return;
          if (token.cancelled) continue;
          if (candidate.expired(clock())) break;
          _candidates[candidate.item.key] = ReleaseCandidate(
              candidate.item, candidate.chinaReleaseDate,
              state: candidate.state == Availability.available
                  ? Availability.available
                  : Availability.retryPending,
              checkedAt: clock(),
              evidenceResourceId: candidate.evidenceResourceId);
        } finally {
          _checking.remove(candidate.item.key);
        }
        await _save();
        if (!_disposed) notifyListeners();
        break;
      }
    }
    await expire();
    await _save();
    if (!_disposed) notifyListeners();
  }

  Future<void> _save() {
    final snapshot = {
      'candidates': _candidates.values.map((c) => c.toJson()).toList()
    };
    return _writes = _writes
        .catchError((Object _) {})
        .then((_) => storage.write('mainland-theatrical-releases-v3', snapshot));
  }

  @override
  void dispose() {
    _disposed = true;
    _resume?.complete();
    _resume = null;
    for (final token in _checking.values) {
      token.cancel();
    }
    super.dispose();
  }
}
