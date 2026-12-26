import 'serial_mp3_eligibility.dart';
import 'dart:convert';
import 'package:shared_preferences/shared_preferences.dart';
import 'resource.dart';
import 'episodic_parser.dart';
import 'search_trace.dart';

class SerialDirectoryListing {
  final List<ShareFile> files;
  final bool complete;
  final int pages;
  const SerialDirectoryListing(this.files, {this.complete = true,this.pages=0});
}

class EpisodeSnapshotFile {
  final ShareFile file;
  final bool available;
  const EpisodeSnapshotFile(this.file, {this.available = true});
}

class EpisodeSourceBinding {
  final String contentKey, kind, directoryFid, directoryPath;
  final ShareCandidate share;
  final bool extracted;
  final String accountScope;
  final List<ShareFile> sourceArchives;
  final Map<String,String> preparedSlots;
  final int preparedRevision;
  bool confirmed, userConfirmed, active;
  String provenance;
  List<EpisodeSnapshotFile> snapshot;
  DateTime? lastRefresh;
  bool complete;
  EpisodeSourceBinding(
      {required this.contentKey,
      required this.kind,
      required this.share,
      required this.directoryFid,
      required this.directoryPath,
      this.preparedSlots = const {},
      this.preparedRevision = 0,
      this.confirmed = false,
      this.userConfirmed = false,
      this.active = false,
      this.provenance = 'candidate',
      this.extracted = false, this.accountScope = '', this.sourceArchives = const [],
      this.snapshot = const [],
      this.lastRefresh,
      this.complete = true});
  String get identity => extracted ? 'extract:$accountScope:$directoryFid' : '${share.shareId}:$directoryFid';
  String get extractionStatus {
    final missing = snapshot.where((r) => !r.available).length;
    if(share.source=='save-only') {
      if(snapshot.isNotEmpty && missing==snapshot.length)return '转存文件暂不可用 · 可核实';
      if(missing>0)return '转存文件部分不可用 · 可核实';
      return confirmed?'已转存 · 节目身份已确认':'已转存 · 播放仍需媒体验证';
    }
    if (snapshot.isNotEmpty && missing == snapshot.length) return '解压结果暂不可用 · 可恢复';
    if (missing > 0) return '解压结果部分失效 · 可恢复';
    return confirmed ? '已解压 · 已确认' : '已解压，待确认';
  }
  void refresh(SerialDirectoryListing listing) {
    final seen = listing.files.map((f) => f.identity.id).toSet();
    snapshot = [
      for (final f in listing.files) EpisodeSnapshotFile(f),
      for (final old in snapshot)
        if (!seen.contains(old.file.identity.id))
          EpisodeSnapshotFile(old.file,
              available: listing.complete ? false : old.available)
    ];
    complete = listing.complete;
    lastRefresh = DateTime.now();
  }

  Map<String, dynamic> toJson() => {
        'preparedSlots':preparedSlots,
        'preparedRevision':preparedRevision,
        'contentKey': contentKey,
        'kind': kind,
        'share': share.toJson(),
        'directoryFid': directoryFid,
        'directoryPath': directoryPath,
        'confirmed': confirmed,
        'userConfirmed': userConfirmed,
        'active': active,
        'provenance': provenance,
        'complete': complete,
        'lastRefresh': lastRefresh?.toIso8601String(),
        'extracted': extracted, 'accountScope': accountScope,
        'sourceArchives': sourceArchives.map(serializeSerialFile).toList(),
        'snapshot': [
          for (final r in snapshot)
            {...serializeSerialFile(r.file), 'available': r.available}
        ]
      };
  factory EpisodeSourceBinding.fromJson(Map d) {
    final share =
        ShareCandidate.fromJson(Map<String, dynamic>.from(d['share']));
    return EpisodeSourceBinding(
        preparedSlots:Map<String,String>.from(d['preparedSlots']??{}),
        preparedRevision:(d['preparedRevision'] as num?)?.toInt()??0,
        contentKey: d['contentKey'],
        kind: d['kind'],
        share: share,
        directoryFid: d['directoryFid'],
        directoryPath: d['directoryPath'],
        confirmed: d['confirmed'] == true,
        userConfirmed: d['userConfirmed'] == true,
        active: d['active'] == true,
        provenance: d['provenance'] ?? 'candidate',
        extracted: d['extracted'] == true, accountScope: d['accountScope'] ?? '',
        sourceArchives: [for (final f in (d['sourceArchives'] ?? [])) deserializeSerialFile(f, share)],
        complete: d['complete'] != false,
        lastRefresh: DateTime.tryParse(d['lastRefresh'] ?? ''),
        snapshot: [
          for (final f in d['snapshot'] ?? [])
            EpisodeSnapshotFile(
                deserializeSerialFile(f, share),
                available: f['available'] != false)
        ]);
  }
}

/// Only exact archive references plus continuous media provenance establish
/// the original source. Names, episode numbers and cloud job names do not.
String? extractedSourceKey(EpisodeSourceBinding b) {
  if (b.preparedSlots.isNotEmpty) return null; // One explicit logical work may combine multiple sources.
  if (!b.extracted || b.accountScope.isEmpty || b.snapshot.isEmpty || b.sourceArchives.isEmpty) return null;
  final archives = {for (final a in b.sourceArchives) a.id: a};
  final origins = <String>{};
  for (final a in b.sourceArchives) {
    if (a.accountOwned || a.directory || a.parentId.isEmpty || a.share.shareId == 'owned') return null;
    origins.add(jsonEncode([b.contentKey, b.kind, a.share.shareId, a.parentId]));
  }
  if (origins.length != 1) return null;
  for (final row in b.snapshot) {
    final f = row.file, p = f.provenance;
    final a = p == null ? null : archives[p.originalArchiveFid];
    if (!f.accountOwned || p == null || !p.continuous || p.movieKey != b.contentKey ||
        a == null || p.shareId != a.share.shareId) return null;
  }
  return 'origin:${origins.single}';
}

/// Pure, idempotent migration. Ambiguous records stay separate. An active
/// record wins presentation metadata, while exact file identities are unioned.
List<EpisodeSourceBinding> unifyExtractedBindings(List<EpisodeSourceBinding> rows) {
  final result = <EpisodeSourceBinding>[];
  for (final input in rows) {
    var original = input;
    // Older partial updates could retain media but lose its archive locator.
    // Recover only an exact fid/share reference with a unique parent, already
    // stored under the same work, kind and account; never infer from a name.
    if (input.extracted && input.sourceArchives.isNotEmpty) {
      final refs = {for(final a in input.sourceArchives) a.identity.id:a};
      for(final row in input.snapshot) {
        final p=row.file.provenance;
        if(p == null || !p.continuous || p.movieKey != input.contentKey) continue;
        final found = <String,ShareFile>{};
        for(final candidate in rows.where((r)=>r.extracted && r.contentKey==input.contentKey &&
            r.kind==input.kind && r.accountScope==input.accountScope)) {
          for(final a in candidate.sourceArchives.where((a)=>!a.accountOwned &&
              a.id==p.originalArchiveFid && a.share.shareId==p.shareId)) {
            found[jsonEncode([a.share.shareId,a.parentId,a.id])]=a;
          }
        }
        if(found.length==1) refs.putIfAbsent(found.values.single.identity.id,()=>found.values.single);
      }
      original=EpisodeSourceBinding.fromJson({...input.toJson(),
        'sourceArchives':refs.values.map(serializeSerialFile).toList()});
    }
    final key = extractedSourceKey(original);
    if (key == null) { result.add(original); continue; }
    final b = EpisodeSourceBinding.fromJson({...original.toJson(), 'directoryFid':key});
    final index = result.indexWhere((r) => r.identity == b.identity);
    if (index < 0) { result.add(b); continue; }
    final old = result[index];
    final selected = old.active ? old : b.active ? b : old;
    final files = <String,EpisodeSnapshotFile>{};
    for (final r in [...old.snapshot, ...b.snapshot]) {
      final previous = files[r.file.identity.id];
      if (previous == null || r.available) files[r.file.identity.id] = r;
    }
    final archives = <String,ShareFile>{for (final a in [...old.sourceArchives,...b.sourceArchives]) a.identity.id:a};
    result[index] = EpisodeSourceBinding.fromJson({...selected.toJson(),
      'confirmed':old.confirmed || b.confirmed, 'userConfirmed':old.userConfirmed || b.userConfirmed,
      'active':old.active || b.active,
      'sourceArchives':archives.values.map(serializeSerialFile).toList(),
      'snapshot':[for(final r in files.values) {...serializeSerialFile(r.file),'available':r.available}]});
  }
  return result;
}

class EpisodeBindingStore {
  final SharedPreferences prefs;
  final String profile;
  EpisodeBindingStore(this.prefs, {this.profile = 'default'});
  String key(String content) => 'serial.bindings.v1:$profile:$content';
  /// Explicit local read-only snapshot for reference/cleanup audits. Never
  /// serializes ShareCandidate.password, credentials or playable URLs.
  void traceReferences() {
    for (final storageKey in prefs.getKeys().where((k)=>k.startsWith('serial.bindings.v1:'))) {
      final value = jsonDecode(prefs.getString(storageKey) ?? '[]') as List;
      for (final item in value) {
        final b=EpisodeSourceBinding.fromJson(item as Map);
        searchTrace('serialBindingAudit',{'storageKey':storageKey,'contentKey':b.contentKey,
          'kind':b.kind,'identity':b.identity,'accountScope':b.accountScope,
          'directoryFid':b.directoryFid,'extracted':b.extracted,'confirmed':b.confirmed,
          'userConfirmed':b.userConfirmed,'active':b.active,'complete':b.complete});
        for(final a in b.sourceArchives) {
          searchTrace('serialArchiveReference',{'binding':b.identity,'contentKey':b.contentKey,
            'share':a.share.shareId,'parentFid':a.parentId,'archiveFid':a.id});
        }
        for(final row in b.snapshot) {
          searchTrace('serialMediaReference',{'binding':b.identity,'contentKey':b.contentKey,
            'fileFid':row.file.id,'parentFid':row.file.parentId,'name':row.file.name,
            'accountOwned':row.file.accountOwned,'available':row.available,
            'size':row.file.size,'provenance':row.file.provenance?.toJson()});
        }
      }
    }
  }
  List<EpisodeSourceBinding> load(String content) {
    try {
      return unifyExtractedBindings((jsonDecode(prefs.getString(key(content)) ?? '[]') as List)
          .map((row) => EpisodeSourceBinding.fromJson(row as Map))
          .toList());
    } catch (_) {
      throw StateError('片源记录无法完整读取，已停止迁移；请保留数据');
    }
  }

  Future<void> save(String content, List<EpisodeSourceBinding> rows) async {
    // A foreground page may hold a snapshot from before a background item completed.
    // Preserve only additive owned results; explicit availability/selection updates still win.
    final latest=load(content);
    final merged=<EpisodeSourceBinding>[];
    for(final row in rows) {
      final owned=row.extracted || row.snapshot.any((r)=>r.file.accountOwned);
      final previous=latest.where((b)=>b.identity==row.identity && b.accountScope==row.accountScope).firstOrNull;
      if(owned && previous!=null) {
        if(row.directoryFid=='smart:$content' && row.preparedSlots.isNotEmpty && previous.preparedSlots.isNotEmpty) {
          final base=row.preparedRevision>=previous.preparedRevision?row:previous;
          final other=identical(base,row)?previous:row;
          final otherSlots={...other.preparedSlots};
          for(final unit in EpisodeProjection.fromBinding(other).units) {
            final slot=unit.resources.map((r)=>other.preparedSlots[r.file.identity.id]).whereType<String>().firstOrNull;
            if(slot!=null)for(final r in unit.resources)otherSlots[r.file.identity.id]=slot;
          }
          final ids=base.snapshot.map((r)=>r.file.identity.id).toSet(),active=base.preparedSlots.values.toSet();
          final snapshot=[...base.snapshot,...other.snapshot.where((r)=>!ids.contains(r.file.identity.id)&&!active.contains(otherSlots[r.file.identity.id]))];
          merged.add(EpisodeSourceBinding.fromJson({...base.toJson(),
            'preparedSlots':{for(final r in snapshot)if((base.preparedSlots[r.file.identity.id]??otherSlots[r.file.identity.id])!=null)r.file.identity.id:base.preparedSlots[r.file.identity.id]??otherSlots[r.file.identity.id]},
            'snapshot':snapshot.map((r)=>{...serializeSerialFile(r.file),'available':r.available}).toList(),
            'sourceArchives':{for(final f in [...other.sourceArchives,...base.sourceArchives])f.identity.id:f}.values.map(serializeSerialFile).toList()}));
          continue;
        }
        final ids=row.snapshot.map((r)=>r.file.identity.id).toSet();
        merged.add(EpisodeSourceBinding.fromJson({...row.toJson(),
          'snapshot':[...row.snapshot.map((r)=>{...serializeSerialFile(r.file),'available':r.available}),
            ...previous.snapshot.where((r)=>!ids.contains(r.file.identity.id)).map((r)=>{...serializeSerialFile(r.file),'available':r.available})],
          'sourceArchives':{for(final f in [...previous.sourceArchives,...row.sourceArchives])f.identity.id:f}.values.map(serializeSerialFile).toList()}));
      } else {merged.add(row);}
    }
    final ids=merged.map((b)=>b.identity).toSet();
    merged.addAll(latest.where((b)=>!ids.contains(b.identity) && (b.extracted || b.snapshot.any((r)=>r.file.accountOwned))));
    if (!await prefs.setString(key(content), jsonEncode(merged.map((b) => b.toJson()).toList()))) {
      throw StateError('片源记录保存失败');
    }
  }
  /// Takes files out of the prepared list of [content]. [save] only ever adds
  /// to it, so files that turned out to be another show need their own way out.
  Future<void> dropPrepared(String content, Set<String> ids) async {
    final rows = <Map<String, dynamic>>[];
    for (final b in load(content)) {
      final json = b.toJson();
      if (b.directoryFid == 'smart:$content') {
        final left = b.snapshot.where((r) => !ids.contains(r.file.identity.id)).toList();
        if (left.isEmpty && b.snapshot.isNotEmpty) continue;
        json['snapshot'] = [for (final r in left) {...serializeSerialFile(r.file), 'available': r.available}];
        json['preparedSlots'] = {for (final e in b.preparedSlots.entries) if (!ids.contains(e.key)) e.key: e.value};
      }
      rows.add(json);
    }
    if (!await prefs.setString(key(content), jsonEncode(rows))) throw StateError('片源记录保存失败');
  }
  void confirm(List<EpisodeSourceBinding> rows, EpisodeSourceBinding binding,
      {required bool user, bool activate = true}) {
    if (!rows.any((b) => b.identity == binding.identity)) rows.add(binding);
    binding.confirmed = true;
    binding.userConfirmed = binding.userConfirmed || user;
    binding.provenance =
        binding.userConfirmed ? 'user' : 'system high-confidence';
    if (activate)
      for (final b in rows) b.active = b.identity == binding.identity;
  }
}

class EpisodeUnit {
  final EpisodeLocator locator;
  final List<EpisodeSnapshotFile> resources;
  final String? localKey;
  EpisodeUnit(this.locator, this.resources, {this.localKey});
  String get key => localKey ?? locator.key;
  bool get available => resources.any((r) => r.available);
}

class EpisodeProjection {
  final List<EpisodeUnit> units;
  final List<EpisodeSnapshotFile> raw;
  const EpisodeProjection(this.units, this.raw);
  factory EpisodeProjection.fromBinding(EpisodeSourceBinding binding, {Set<String> verifiedVideos = const {}, Set<String> directoryMp3Candidates = const {}}) {
    final groups = <String, EpisodeUnit>{}, raw = <EpisodeSnapshotFile>[];
    final siblings = binding.snapshot.map((r) => r.file).toList();
    for (final row in binding.snapshot) {
      var locator = EpisodicParser.parse(row.file,
          verifiedVideo: verifiedVideos.contains(row.file.identity.id),
          directoryMp3Eligible: directoryMp3Candidate(row.file,directoryMp3Candidates),
          kind: binding.kind,
          showConfirmed: binding.confirmed,
          siblings: siblings);
      final prepared=binding.preparedSlots[row.file.identity.id];
      if(prepared!=null&&binding.extracted&&binding.confirmed&&binding.accountScope.isNotEmpty&&row.file.accountOwned){
        final match=RegExp(r'^(\d+):(\d+)$').firstMatch(prepared);
        if(match!=null)locator=EpisodeLocator(confidence:EpisodeConfidence.high,scheme:'season_episode',season:int.parse(match[1]!),episodes:[int.parse(match[2]!)],reason:'PREPARED_EXACT_MEDIA_BINDING');
        else if(binding.kind=='variety'){
          try{final parts=jsonDecode(prepared);if(parts is List&&parts.length==5&&parts[0]=='variety')
            locator=EpisodeLocator(confidence:EpisodeConfidence.high,scheme:parts[1]!=null?'date':'issue',date:parts[1],issue:parts[2],part:parts[3],variant:parts[4],reason:'PREPARED_EXACT_MEDIA_BINDING');}catch(_){}
        }
      }
      // Repair only this application's exact owned smart-work binding, never arbitrary folders.
      if(prepared==null && binding.directoryFid=='smart:${binding.contentKey}' &&
          binding.confirmed && binding.extracted && row.file.accountOwned && binding.kind=='tv' &&
          locator.part==null && locator.variant==null) {
        final bare=RegExp(r'^(\d{1,3})\.(?:mkv|mp4|ts|avi)$',caseSensitive:false).firstMatch(row.file.name);
        final number=locator.episodes.length==1?locator.episodes.single:bare==null?null:int.tryParse(bare[1]!);
        final matches=binding.preparedSlots.values.toSet().where((v){
          final m=RegExp(r'^(\d+):(\d+)$').firstMatch(v);
          return m!=null && int.parse(m[2]!)==number && (locator.season==null || int.parse(m[1]!)==locator.season);
        }).toList();
        if(matches.length==1) {
          final parts=matches.single.split(':');
          locator=EpisodeLocator(confidence:EpisodeConfidence.high,scheme:'season_episode',
              season:int.parse(parts.first),episodes:[int.parse(parts.last)],reason:'SMART_OWNED_ALIAS');
        }
      }
      // A single verified output may inherit the trusted single-episode ZIP locator.
      // Never infer this for multiple outputs, another share, or unconfirmed bindings.
      if(!locator.structured && binding.confirmed && binding.extracted && row.file.provenance!=null){
        final proof=row.file.provenance!;
        final originals=binding.sourceArchives.where((a)=>a.id==proof.originalArchiveFid && a.share.shareId==proof.shareId).toList();
        final outputs=binding.snapshot.where((r)=>r.file.provenance?.savedArchiveFid==proof.savedArchiveFid).length;
        if(originals.length==1 && outputs==1 && proof.savedArchiveFid.isNotEmpty)
          locator=EpisodicParser.parse(originals.single,kind:binding.kind,verifiedVideo:true,showConfirmed:true);
      }
      if (!locator.structured) {
        raw.add(row);
        continue;
      }
      final key = locator.scheme == 'special' && locator.issue == null
          ? '${locator.key}:${row.file.name}'
          : locator.key;
      final unit = groups.putIfAbsent(
          key, () => EpisodeUnit(locator, [], localKey: key));
      if (!unit.resources
          .any((r) => r.file.identity.id == row.file.identity.id))
        unit.resources.add(row);
    }
    for(final unit in groups.values) {
      unit.resources.sort((a,b)=>(binding.preparedSlots.containsKey(b.file.identity.id)?1:0)-(binding.preparedSlots.containsKey(a.file.identity.id)?1:0));
    }
    final units = groups.values.toList()
      ..sort((a, b) {
        final l = a.locator, r = b.locator;
        if (l.date != null && r.date != null) {
          final date = r.date!.compareTo(l.date!);
          if (date != 0) return date;
        }
        final season = (l.season ?? -1).compareTo(r.season ?? -1);
        if (season != 0) return season;
        final number =
            (l.episodes.firstOrNull ?? int.tryParse(l.issue ?? '') ?? 100000)
                .compareTo(r.episodes.firstOrNull ??
                    int.tryParse(r.issue ?? '') ??
                    100000);
        if (number != 0) return number;
        final part = ['上', '中', '下']
            .indexOf(l.part ?? '')
            .compareTo(['上', '中', '下'].indexOf(r.part ?? ''));
        return part != 0 ? part : a.key.compareTo(b.key);
      });
    return EpisodeProjection(units, raw);
  }
}

// Non-secret stable metadata only. Never serialize credentials or CDN URLs.
Map<String,dynamic> serializeSerialFile(ShareFile f) => {
 'id':f.id,'parentId':f.parentId,'name':f.name,'size':f.size,
 'videoWidth':f.videoWidth,'videoHeight':f.videoHeight,'duration':f.duration,'path':f.path,'directory':f.directory,
 'share':f.share.toJson(),'accountOwned':f.accountOwned,
 'modified':f.modified?.toIso8601String(),'provenance':f.provenance?.toJson(),
 'ancestorFids':f.ancestorFids,
};
ShareFile deserializeSerialFile(Map d, ShareCandidate fallback) => ShareFile(
 share:d['share'] is Map ? ShareCandidate.fromJson(Map<String,dynamic>.from(d['share'])) : fallback,
 id:d['id'],parentId:d['parentId'],name:d['name'],size:d['size'],videoWidth:d['videoWidth']??0,videoHeight:d['videoHeight']??0,
 duration:(d['duration'] as num? ?? 0).toDouble(),path:d['path'],
 directory:d['directory']==true,accountOwned:d['accountOwned']==true,
 modified:DateTime.tryParse(d['modified'] ?? ''),
 provenance:d['provenance'] is Map ? ResourceProvenance.fromJson(d['provenance']) : null,
 ancestorFids:List<String>.from(d['ancestorFids'] ?? []));
