import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../models/content_item.dart';
import 'serial_progress.dart';
import 'serial_program_progress.dart';

bool progressContinuing(int position, int duration, bool watched) =>
    !watched && position >= 300000 && duration > 0 && position / duration < .95;
int progressResumeMs(int position, int duration, bool watched) =>
    progressContinuing(position, duration, watched)
        ? (position - 30000).clamp(0, position)
        : 0;

/// Leaving with under five minutes left, or 92% or more seen, counts as
/// watched: end credits and next-episode previews are rarely sat through.
/// Short items need at least three quarters seen.
bool watchedThrough(int positionMs, int durationMs) {
  if (durationMs <= 0 || positionMs < 0 || positionMs > durationMs) return false;
  final seen = positionMs / durationMs;
  return seen >= .92 || (durationMs - positionMs <= 300000 && seen >= .75);
}

class SerialWatchState {
  final String key, lastResourceId;
  final int positionMs, durationMs;
  final bool watched;
  final int manualRevision;
  final DateTime? playedAt;
  final ContentItem? item;
  const SerialWatchState(this.key, this.positionMs, this.durationMs,
      this.watched, this.lastResourceId,
      {this.playedAt, this.item, this.manualRevision = 0});
  bool get continuing => item?.contentType=='tv' ? !watched && positionMs>=60000 && durationMs>0 && positionMs/durationMs<.95 : progressContinuing(positionMs,durationMs,watched);
  int get resumeMs => continuing ? (positionMs-30000).clamp(0,positionMs) : 0;
  String get displaySlot {
    try {
      final identity = jsonDecode(key), slot = identity[3];
      if (slot is List &&
          slot.length >= 3 &&
          ['episode', 'date', 'issue'].contains(slot[0])) {
        return '${slot[2]}${slot.length > 3 && slot[3] != null ? ' · ${slot[3]}' : ''}${slot.length > 4 && slot[4] != null ? ' · ${slot[4]}' : ''}';
      }
    } catch (_) {}
    return '上次观看';
  }

  Map<String, dynamic> toJson() => {
        'key': key,
        'positionMs': positionMs,
        'durationMs': durationMs,
        'watched': watched,
        'lastResourceId': lastResourceId,
        'manualRevision': manualRevision,
        if (playedAt != null) 'playedAt': playedAt!.toIso8601String(),
        if (item != null) 'item': item!.toJson()
      };
  factory SerialWatchState.fromJson(Map d) {
    if (d['key'] is! String ||
        d['positionMs'] is! int ||
        d['durationMs'] is! int ||
        d['positionMs'] < 0 ||
        d['durationMs'] <= 0 ||
        d['positionMs'] > d['durationMs'] ||
        d['lastResourceId'] is! String)
      throw const FormatException('Invalid serial progress');
    if(d.containsKey('manualRevision') && (d['manualRevision'] is! int || d['manualRevision'] < 0)) throw const FormatException('Invalid manual revision');
    ContentItem? item;
    try {
      final identity = jsonDecode(d['key']);
      if (d['item'] is Map && identity is List && identity.length == 4) {
        final candidate =
            ContentItem.fromJson(Map<String, dynamic>.from(d['item']));
        if (candidate.key == identity[1]) item = candidate;
      }
    } catch (_) {
      /* Optional display metadata cannot invalidate existing progress. */
    }
    return SerialWatchState(d['key'], d['positionMs'], d['durationMs'],
        d['watched'] == true, d['lastResourceId'],
        playedAt:
            d['playedAt'] is String ? DateTime.tryParse(d['playedAt']) : null,
        item: item, manualRevision: d['manualRevision'] is int ? d['manualRevision'] : 0);
  }
}

/// Profile + exact provider identity owns progress; a resource is a preference.
/// `tmdbId` is the legacy storage field; native Douban keys use `douban:<id>`.
class MovieWatchState {
  final String profileId, tmdbId;
  final ContentItem item;
  final bool watched;
  final int positionMs, durationMs;
  final String? lastResourceId;
  final DateTime playedAt;
  final DateTime? completedAt;
  const MovieWatchState(
      {required this.profileId,
      required this.tmdbId,
      required this.item,
      required this.watched,
      required this.positionMs,
      required this.durationMs,
      required this.playedAt,
      this.lastResourceId,
      this.completedAt});
  bool get continuing => progressContinuing(positionMs, durationMs, watched);
  int get resumeMs => progressResumeMs(positionMs, durationMs, watched);
  Map<String, dynamic> toJson() => {
        'profileId': profileId,
        'tmdbId': tmdbId,
        'item': item.toJson(),
        'watched': watched,
        'positionMs': positionMs,
        'durationMs': durationMs,
        'lastResourceId': lastResourceId,
        'playedAt': playedAt.toIso8601String(),
        'completedAt': completedAt?.toIso8601String()
      };
  factory MovieWatchState.fromJson(Map<String, dynamic> d) => MovieWatchState(
      profileId: d['profileId'],
      tmdbId: d['tmdbId'],
      item: ContentItem.fromJson(Map<String, dynamic>.from(d['item'])),
      watched: d['watched'] == true,
      positionMs: d['positionMs'],
      durationMs: d['durationMs'],
      lastResourceId: d['lastResourceId'],
      playedAt: DateTime.parse(d['playedAt']),
      completedAt: DateTime.tryParse(d['completedAt'] ?? ''));
}

class MovieWatchStateStore extends ChangeNotifier {
  final SharedPreferences preferences;
  final Map<String, MovieWatchState> _states = {};
  final Map<String, SerialWatchState> _serial = {};
  final Map<String, Map<String, dynamic>> _stateOnly = {};
  Map<String, dynamic> _serialExtras = {};
  final Map<String,SerialProgramState> _programs = {};
  bool _serialReadable = true;
  Future<void> _writes = Future.value();
  final Map<String, Map<String,dynamic>> _visibility = {};
  Future<void> _visibilityWrites = Future.value();
  String _visibilityKey(String profile,ContentItem item) {
    if(item.contentType!='movie')return jsonEncode([profile,item.contentType,item.key]);
    final ids={..._movieIds(item)};
    bool changed;
    do {
      changed=false;
      for(final row in _states.values.where((s)=>s.profileId==profile)) {
        final linked={row.tmdbId,..._movieIds(row.item)};
        if(linked.any(ids.contains)) {final before=ids.length;ids.addAll(linked);changed=changed || ids.length!=before;}
      }
    } while(changed);
    final existing=[for(final id in ids)jsonEncode([profile,'movie',id])].where(_visibility.containsKey).toList()
      ..sort((a,b)=>(_visibility[b]!['revision'] as int).compareTo(_visibility[a]!['revision'] as int));
    return existing.firstOrNull ?? jsonEncode([profile,'movie',movieId(item) ?? item.key]);
  }
  bool isContinueHidden(String profile,ContentItem item) => _visibility[_visibilityKey(profile,item)]?['hidden']==true;
  int continueRevision(String profile,ContentItem item) => _visibility[_visibilityKey(profile,item)]?['revision'] as int? ?? 0;
  Future<void> _saveVisibility() {
    final snapshot=jsonEncode(_visibility);
    return _visibilityWrites=_visibilityWrites.catchError((Object _){}).then((_) async {
      if(!await preferences.setString('continue-visibility-v1',snapshot)) throw StateError('Visibility save failed');
    });
  }
  Future<void> hideContinue(String profile,ContentItem item) async {
    final key=_visibilityKey(profile,item), old=_visibility[key];
    _visibility[key]={'hidden':true,'revision':continueRevision(profile,item)+1};
    try {await _saveVisibility();} catch(_) {if(old==null){_visibility.remove(key);}else{_visibility[key]=old;}rethrow;}
    notifyListeners();
  }
  // Captured by the explicit play call; viewing details never invokes this.
  Future<int> beginContinuePlayback(String profile,ContentItem item) async {
    final key=_visibilityKey(profile,item), revision=continueRevision(profile,item)+1;
    _visibility[key]={'hidden':isContinueHidden(profile,item),'revision':revision};
    await _saveVisibility();return revision;
  }
  Future<void> acceptContinuePlayback(String profile,ContentItem item,int? revision) async {
    if(revision==null || revision!=continueRevision(profile,item) || !isContinueHidden(profile,item))return;
    final key=_visibilityKey(profile,item),old=_visibility[key]!;
    final next=<String,dynamic>{'hidden':false,'revision':revision};
    _visibility[key]=next;
    try {await _saveVisibility();} catch(_) {if(identical(_visibility[key],next))_visibility[key]=old;rethrow;}
    notifyListeners();
  }
  MovieWatchStateStore(this.preferences) {
    try {
      final raw=jsonDecode(preferences.getString('continue-visibility-v1') ?? '{}');
      for(final key in (raw as Map).keys) {
        final row=raw[key];
        if(key is String && row is Map && row['hidden'] is bool && row['revision'] is int && row['revision']>=0) _visibility[key]=Map<String,dynamic>.from(row);
      }
    } catch(_) {/* Optional visibility metadata never changes progress. */}

    try {
      for (final d
          in jsonDecode(preferences.getString('movie-watch-v2') ?? '[]')
              as List) {
        final state = MovieWatchState.fromJson(Map<String, dynamic>.from(d));
        _states[_key(state.profileId, state.tmdbId)] = state;
      }
    } catch (_) {/* Invalid local state cannot prevent browsing. */}
    try {
      final raw = preferences.getString('serial-watch-v1');
      if (raw != null) {
        final data = jsonDecode(raw);
        if (data is! Map || data['schema'] != 1 || data['rows'] is! List)
          throw const FormatException('Invalid progress schema');
        _serialExtras = Map<String, dynamic>.from(data)..remove('rows')..remove('stateOnlyRows')..remove('programRows');
        if (data['episodeStateExtension'] != null && data['episodeStateExtension'] != 1) throw const FormatException('Unknown state extension');
        for(final d in data['programRows'] ?? []) {
          final program=SerialProgramState.fromJson(d);
          if(_programs.containsKey(program.key)) throw const FormatException('Duplicate program');
          _programs[program.key]=program;
        }
        for (final d in data['stateOnlyRows'] ?? []) {
          if (d is! Map || d['key'] is! String || d['watched'] is! bool || d['manualRevision'] is! int || d['manualRevision'] < 0 || _stateOnly.containsKey(d['key'])) throw const FormatException('Invalid state-only row');
          _stateOnly[d['key']] = Map<String, dynamic>.from(d);
        }
        for (final d in data['rows']) {
          final state = SerialWatchState.fromJson(d);
          if (_serial.containsKey(state.key) || _stateOnly.containsKey(state.key))
            throw const FormatException('Duplicate progress');
          _serial[state.key] = state;
        }
      }
    } catch (_) {
      _serial.clear();
      _stateOnly.clear();
      _programs.clear();
      _serialReadable = false;
    }
  }
  SerialWatchState? getSerial(SerialProgressContext context) =>
      _serial[context.key];

  /// Copy a proven same-work physical alias into its logical slot; retain the original receipt.
  Future<void> inheritPreparedProgress(SerialProgressContext target, Set<String> aliases) {
    if(!target.logical || _serial.containsKey(target.key) || aliases.isEmpty)return Future.value();
    final old=_serial.values.where((row){
      if(!aliases.contains(row.lastResourceId))return false;
      try{final key=jsonDecode(row.key);return key[0]==target.profile&&key[1]==target.contentKey&&key[2]==target.kind;}catch(_){return false;}
    }).toList()..sort((a,b)=>(b.playedAt??DateTime(0)).compareTo(a.playedAt??DateTime(0)));
    if(old.isEmpty)return Future.value();
    return _serialUpdate((rows,marks,programs){
      if(rows.containsKey(target.key)||marks.containsKey(target.key))return;
      final r=old.first;
      rows[target.key]=SerialWatchState(target.key,r.positionMs,r.durationMs,r.watched,r.lastResourceId,
          playedAt:r.playedAt,item:target.item,manualRevision:r.manualRevision);
      final program=programs[serialProgramKey(target.profile,target.contentKey)];
      if(program!=null && program.lastEpisodeKey==r.key)programs[program.key]=SerialProgramState(
          profile:program.profile,contentKey:program.contentKey,item:program.item,lastEpisodeKey:target.key,
          bindingIdentity:target.bindingIdentity,lastResourceId:program.lastResourceId,playedAt:program.playedAt,
          completionKey:program.completionKey==r.key?target.key:program.completionKey,
          revision:program.revision,hidden:program.hidden,active:program.active);
    });
  }

  /// Read-only identities of this exact work/profile; no schema or state changes.
  bool get serialProgressReadable => _serialReadable;
  List<String> serialIdentityKeys(String profile,String contentKey) => List.unmodifiable(
    {..._serial.keys,..._stateOnly.keys}.where((key) {
      try {final value=jsonDecode(key);return value is List && value.length==4 &&
        value[0]==profile && value[1]==contentKey && value[2]=='tv';} catch(_){return false;}
    }));

  /// One card per exact program identity, never grouped by title or filename.
  List<SerialWatchState> serialContinuing(String profile) {
    final latest = <String, SerialWatchState>{};
    for (final state in _serial.values) {
      if (!state.continuing || state.playedAt == null || state.item == null)
        continue;
      try {
        final identity = jsonDecode(state.key);
        if (identity is! List ||
            identity.length != 4 ||
            identity[0] != profile ||
            identity[1] != state.item!.key) continue;
        if(state.item!.contentType=='tv' && _programs[serialProgramKey(profile,state.item!.key)]?.hidden==true) continue;
        final old = latest[state.item!.key];
        if (old == null || state.playedAt!.isAfter(old.playedAt!))
          latest[state.item!.key] = state;
      } catch (_) {
        continue;
      }
    }
    return latest.values.toList()
      ..sort((a, b) => b.playedAt!.compareTo(a.playedAt!));
  }

  /// The programme of one variety show to open on: the one left unfinished
  /// (as on the home card), else the one finished last.
  SerialWatchState? varietyLatest(String profile, String contentKey) {
    SerialWatchState? latest(bool Function(SerialWatchState) accept) {
      SerialWatchState? found;
      for (final state in _serial.values) {
        if (state.playedAt == null || !accept(state) ||
            found != null && !state.playedAt!.isAfter(found.playedAt!)) continue;
        try {
          final id = jsonDecode(state.key);
          if (id is List && id.length == 4 && id[0] == profile &&
              id[1] == contentKey && id[2] == 'variety') found = state;
        } catch (_) {}
      }
      return found;
    }

    return latest((s) => s.continuing) ?? latest((s) => s.watched);
  }

  int serialRevision(SerialProgressContext context) => _serial[context.key]?.manualRevision ?? (_stateOnly[context.key]?['manualRevision'] as int? ?? 0);
  /// Watched flag by stable progress key (see [SerialProgressContext.key]).
  /// Whether this profile finished the programme played from [resourceId]
  /// (a prepared file of this series or variety show).
  bool serialResourceWatched(String profile, String contentKey, String resourceId) =>
    _serial.values.any((r) => r.watched && r.lastResourceId == resourceId && (() {
      try {final v = jsonDecode(r.key); return v is List && v.length == 4 && v[0] == profile && v[1] == contentKey;}
      catch (_) {return false;}
    })());
  bool serialKeyWatched(String key) => _serial[key]?.watched ?? (_stateOnly[key]?['watched'] == true);
  bool isSerialWatched(SerialProgressContext context) => _serial[context.key]?.watched ?? (_stateOnly[context.key]?['watched'] == true);

  Future<void> _serialUpdate(void Function(Map<String, SerialWatchState>, Map<String, Map<String, dynamic>>, Map<String,SerialProgramState>) update) {
    return _writes = _writes.catchError((Object _) {}).then((_) async {
      if (!_serialReadable) throw StateError('Serial progress unreadable');
      final next = {..._serial};
      final marks = {for(final e in _stateOnly.entries) e.key: {...e.value}};
      final programs={..._programs};
      update(next, marks, programs);
      if (next.keys.any(marks.containsKey)) throw StateError('Conflicting serial state');
      final raw = jsonEncode({..._serialExtras, 'schema': 1,
        'rows': next.values.map((s)=>s.toJson()).toList(),
        'episodeStateExtension': 1, 'stateOnlyRows': marks.values.toList(),
        'programRows':programs.values.map((s)=>s.toJson()).toList()});
      try {
        if (!await preferences.setString('serial-watch-v1', raw)) throw StateError('Serial progress save failed');
      } catch (_) {
        try { await preferences.reload(); } catch (_) { _serialReadable = false; }
        rethrow;
      }
      _serial..clear()..addAll(next);
      _stateOnly..clear()..addAll(marks);
      _programs..clear()..addAll(programs);
      notifyListeners();
    });
  }

  Future<void> markSerial(SerialProgressContext context, bool watched, {SerialProgressContext? confirmedPreviousContext}) => _serialUpdate((rows, marks, programs) {
    final key=context.key, old=rows[key];
    final revision=(old?.manualRevision ?? (marks[key]?['manualRevision'] as int? ?? 0))+1;
    if(old != null) {
      rows[key]=SerialWatchState(key, watched ? old.positionMs : 0, old.durationMs, watched, old.lastResourceId,
        playedAt: old.playedAt, item: old.item, manualRevision: revision);
    } else {
      marks[key]={'key':key,'watched':watched,'manualRevision':revision,'origin':'manual'};
    }
    // Explicit same-file assignment is user evidence, not filename inference.
    final previous=confirmedPreviousContext;
    if(previous!=null && !previous.logical && context.logical && previous.profile==context.profile && previous.contentKey==context.contentKey) {
      final programKey=serialProgramKey(context.profile,context.contentKey),p=programs[serialProgramKey(context.profile,context.contentKey)] ?? serialProgram(context.profile,context.contentKey);
      if(p!=null && p.lastEpisodeKey==previous.key) {
        final local=rows[previous.key];
        if(local!=null) rows[previous.key]=SerialWatchState(local.key,local.positionMs,local.durationMs,local.watched,local.lastResourceId,playedAt:local.playedAt,item:local.item,manualRevision:local.manualRevision+1);
        else if(marks[previous.key]!=null) marks[previous.key]={...marks[previous.key]!, 'manualRevision':(marks[previous.key]!['manualRevision'] as int)+1};
        programs[programKey]=SerialProgramState(profile:p.profile,contentKey:p.contentKey,item:p.item,lastEpisodeKey:context.key,
          bindingIdentity:context.bindingIdentity,lastResourceId:p.lastResourceId,playedAt:p.playedAt,revision:p.revision+1,hidden:p.hidden,active:p.active);
      }
    }
  });

  SerialProgramState? serialProgram(String profile,String contentKey) {
    final stored=_programs[serialProgramKey(profile,contentKey)];
    if(stored!=null) return stored;
    final old=_serial.values.where((s)=>s.item?.contentType=='tv' && s.item!.key==contentKey && s.playedAt!=null
      && (s.watched || s.positionMs>=60000) && _ownsEpisode(s.key,profile,contentKey)).toList()
      ..sort((a,b)=>b.playedAt!.compareTo(a.playedAt!));
    if(old.isEmpty) return null;
    final last=old.first;
    return SerialProgramState(profile:profile,contentKey:contentKey,item:last.item!,lastEpisodeKey:last.key,
      playedAt:last.playedAt,lastResourceId:last.lastResourceId,active:true);
  }
  bool _ownsEpisode(String key,String profile,String content) {
    try {final id=jsonDecode(key);return id is List && id.length==4 && id[0]==profile && id[1]==content && id[2]=='tv';} catch(_) {return false;}
  }
  List<SerialProgramState> serialPrograms(String profile) {
    final contentKeys=<String>{for(final p in _programs.values) if(p.profile==profile) p.contentKey};
    for(final s in _serial.values) {if(s.item?.contentType=='tv' && _ownsEpisode(s.key,profile,s.item!.key)) contentKeys.add(s.item!.key);}
    return contentKeys.map((key)=>serialProgram(profile,key)).whereType<SerialProgramState>()
      .where((p)=>p.active && !p.hidden && p.playedAt!=null).toList()..sort((a,b)=>b.playedAt!.compareTo(a.playedAt!));
  }
  SerialProgramContinuation? serialContinuation(String profile,ContentItem item,{Iterable<SerialProgressContext> available=const []}) {
    final p=serialProgram(profile,item.key);
    if(p==null || !p.active || p.hidden) return null;
    return resolveSerialContinuation(p,watched:(key)=>_serial[key]?.watched ?? (_stateOnly[key]?['watched']==true),
      available:available,positionMs:_serial[p.lastEpisodeKey]?.positionMs);
  }
  int serialProgramRevision(SerialProgressContext context)=>serialProgram(context.profile,context.contentKey)?.revision ?? 0;
  Future<int> beginSerialPlayback(SerialProgressContext context) async {
    if(context.item.contentType!='tv') return 0;
    var revision=0;
    await _serialUpdate((rows,marks,programs) {
      final old=programs[serialProgramKey(context.profile,context.contentKey)] ?? serialProgram(context.profile,context.contentKey);
      revision=(old?.revision ?? 0)+1;
      programs[serialProgramKey(context.profile,context.contentKey)]=SerialProgramState(profile:context.profile,contentKey:context.contentKey,
        item:old?.item ?? context.item,lastEpisodeKey:old?.lastEpisodeKey ?? context.key,bindingIdentity:old?.bindingIdentity,
        completionKey:old?.completionKey,lastResourceId:old?.lastResourceId,playedAt:old?.playedAt,revision:revision,hidden:old?.hidden ?? false,active:old?.active ?? false);
    });
    return revision;
  }
  Future<void> removeSerialProgram(String profile,ContentItem item)=>_serialUpdate((rows,marks,programs) {
    final old=programs[serialProgramKey(profile,item.key)] ?? serialProgram(profile,item.key);
    if(old==null) return;
    programs[old.key]=SerialProgramState(profile:profile,contentKey:item.key,item:old.item,lastEpisodeKey:old.lastEpisodeKey,
      bindingIdentity:old.bindingIdentity,completionKey:old.completionKey,lastResourceId:old.lastResourceId,playedAt:old.playedAt,
      revision:old.revision+1,hidden:true,active:old.active);
  });

  Future<void> applySerialReceipt(SerialProgressContext context, {int? positionMs, int? durationMs,
      required String resourceId, bool completed=false, bool inferCompletion=true, int? expectedRevision, int? expectedProgramRevision}) {
    final valid=positionMs != null && durationMs != null && positionMs>=0 && durationMs>0 && positionMs<=durationMs;
    if(!completed && !valid) return Future.value();
    return _serialUpdate((rows, marks, programs) {
      final key=context.key, old=rows[key];
      final revision=old?.manualRevision ?? (marks[key]?['manualRevision'] as int? ?? 0);
      if(expectedRevision != null && revision != expectedRevision) return;
      final done=completed || (inferCompletion && valid && watchedThrough(positionMs,durationMs));
      if(old?.watched != true && marks[key]?['watched'] != true) {
        if(valid) {
          marks.remove(key);
          rows[key]=SerialWatchState(key,positionMs,durationMs,done,resourceId,
            playedAt:DateTime.now(),item:context.item,manualRevision:revision);
        } else if(old != null) {
          rows[key]=SerialWatchState(key,old.positionMs,old.durationMs,true,old.lastResourceId,
            playedAt:old.playedAt,item:old.item,manualRevision:revision);
        } else {
          marks[key]={'key':key,'watched':true,'manualRevision':revision,'origin':'completion'};
        }
      }
      if(context.item.contentType=='tv' && (done || (valid && positionMs>=60000))) {
        final oldProgram=programs[serialProgramKey(context.profile,context.contentKey)] ?? serialProgram(context.profile,context.contentKey);
        final lease=oldProgram?.revision ?? 0;
        // Hidden entries require a new explicit play lease, never a background receipt.
        if((expectedProgramRevision!=null && expectedProgramRevision!=lease) || (oldProgram?.hidden==true && expectedProgramRevision==null)) return;
        programs[serialProgramKey(context.profile,context.contentKey)]=SerialProgramState(profile:context.profile,contentKey:context.contentKey,
          item:oldProgram==null?context.item:context.item.fillMissing(oldProgram.item),lastEpisodeKey:key,
          bindingIdentity:context.bindingIdentity,lastResourceId:resourceId,playedAt:DateTime.now(),revision:lease,hidden:false,active:true,
          completionKey:done?key:oldProgram?.completionKey);
      }
    });
  }

  Future<void> recordSerial(SerialProgressContext context, {required int positionMs,
      required int durationMs, required String resourceId, bool completed=false, int? expectedRevision, int? expectedProgramRevision}) =>
    applySerialReceipt(context,positionMs:positionMs,durationMs:durationMs,resourceId:resourceId,
      completed:completed,expectedRevision:expectedRevision,expectedProgramRevision:expectedProgramRevision);

  static List<String> _movieIds(ContentItem item) {
    if (item.contentType != 'movie') return const [];
    final tmdb = item.providerIds['tmdb']?.trim();
    final douban = item.providerIds['douban']?.trim();
    return [
      if (tmdb != null && tmdb.isNotEmpty) tmdb,
      if (douban != null && douban.isNotEmpty) 'douban:$douban'
    ];
  }

  static String? movieId(ContentItem item) => _movieIds(item).firstOrNull;
  // Only explicit provider IDs coexisting on trusted ContentItem metadata link
  // identities. Never infer a relationship from title, filename or resource fid.
  MovieWatchState? _find(String profile, Iterable<String> requested) {
    final ids = requested.toSet();
    if (ids.isEmpty) return null;
    final linked = <MovieWatchState>{};
    bool changed;
    do {
      changed = false;
      for (final row in _states.values.where((s) => s.profileId == profile)) {
        final rowIds = {row.tmdbId, ..._movieIds(row.item)};
        if (rowIds.any(ids.contains) && linked.add(row)) {
          ids.addAll(rowIds);
          changed = true;
        }
      }
    } while (changed);
    if (linked.isEmpty) return null;
    return (linked.toList()..sort((a, b) => b.playedAt.compareTo(a.playedAt)))
        .first;
  }

  MovieWatchState? getForMovie(String profile, ContentItem item) =>
      _find(profile, _movieIds(item));
  static String _key(String profile, String id) => jsonEncode([profile, id]);
  MovieWatchState? get(String profile, String id) => _find(profile, [id]);
  List<MovieWatchState> continuing(String profile) => _states.values
      .where((s) => s.profileId == profile)
      .map((s) => get(profile, s.tmdbId)!)
      .toSet()
      .where((s) => s.continuing && !isContinueHidden(profile,s.item))
      .toList()
    ..sort((a, b) => b.playedAt.compareTo(a.playedAt));
  bool isWatched(String profile, ContentItem item) =>
      getForMovie(profile, item)?.watched == true;
  Future<void> record(
      {required String profileId,
      required ContentItem item,
      required int positionMs,
      required int durationMs,
      required String resourceId,
      bool inferCompletion = true}) async {
    final id = movieId(item);
    if (id == null ||
        positionMs < 0 ||
        durationMs <= 0 ||
        positionMs > durationMs) return;
    final previous = getForMovie(profileId, item), now = DateTime.now();
    final complete = inferCompletion && watchedThrough(positionMs, durationMs);
    final state = MovieWatchState(
        profileId: profileId,
        tmdbId: id,
        item: item,
        watched: complete || previous?.watched == true,
        positionMs: positionMs,
        durationMs: durationMs,
        lastResourceId: resourceId,
        playedAt: now,
        completedAt:
            complete ? previous?.completedAt ?? now : previous?.completedAt);
    _states[_key(profileId, id)] = state;
    await _save();
    notifyListeners();
  }

  Future<void> mark(String profileId, ContentItem item, bool watched,
      {String? resourceId}) async {
    final id = movieId(item);
    if (id == null)
      throw StateError('An exact movie provider identity is required');
    final old = getForMovie(profileId, item), now = DateTime.now();
    _states[_key(profileId, id)] = MovieWatchState(
        profileId: profileId,
        tmdbId: id,
        item: item,
        watched: watched,
        positionMs: watched ? old?.positionMs ?? 0 : 0,
        durationMs: old?.durationMs ?? 0,
        playedAt: old?.playedAt ?? now,
        lastResourceId: resourceId ?? old?.lastResourceId,
        completedAt: watched ? now : null);
    await _save();
    notifyListeners();
  }

  Future<void> _save() {
    final snapshot = jsonEncode(_states.values.map((s) => s.toJson()).toList());
    return _writes = _writes.catchError((Object _) {}).then((_) async {
      if (!await preferences.setString('movie-watch-v2', snapshot))
        throw StateError('Movie state could not be saved');
    });
  }
}
