import 'discovery_storage.dart';
import 'episode_binding.dart';
import 'episodic_parser.dart';
import 'resource.dart';

/// User intent, not media proof. Source references reuse the binding serializer.
class ManualEpisodeAssignment {
  final String contentKey, kind, accountScope;
  final int? season;
  final int episode;
  final ShareFile file;
  final bool extensionRescue;
  const ManualEpisodeAssignment({required this.contentKey, required this.kind,
    required this.episode, required this.file, this.season,
    this.accountScope='', this.extensionRescue=false});
  String get key => '${season ?? "unseasoned"}:$episode';
  String get label => '${season == null ? "" : "第$season季 · "}第$episode${kind=="variety"?"期":"集"}';
  void validate(String content, String expectedKind) {
    if(contentKey!=content || kind!=expectedKind || !['tv','variety'].contains(kind) ||
       episode<1 || episode>999 || season!=null && (season!<0 || season!>99) ||
       file.directory || (!file.isVideo && !extensionRescue) ||
       file.id.isEmpty || file.parentId.isEmpty || file.share.shareId.isEmpty ||
       file.accountOwned && accountScope.isEmpty)
      throw const FormatException('Invalid manual episode reference');
  }
  Map<String,dynamic> toJson()=>{'contentKey':contentKey,'kind':kind,'season':season,
    'episode':episode,'file':serializeSerialFile(file),'accountScope':accountScope,
    'extensionRescue':extensionRescue};
  factory ManualEpisodeAssignment.fromJson(Map d) {
    final f=d['file'] as Map;
    return ManualEpisodeAssignment(contentKey:d['contentKey'],kind:d['kind'],
      episode:d['episode'],season:d['season'],accountScope:d['accountScope'] ?? '',
      extensionRescue:d['extensionRescue']==true,
      file:deserializeSerialFile(f,ShareCandidate.fromJson(Map<String,dynamic>.from(f['share']))));
  }
}

class ManualEpisodeStore {
  final ResourceDiscoveryStorage storage;
  final String profile;
  ManualEpisodeStore(this.storage,{this.profile='default'});
  String key(String content,String kind)=>'serial.manual-episodes:v1:$profile:$kind:$content';
  Future<Map<String,ManualEpisodeAssignment>> load(String content,String kind) async {
    final data=await storage.readCritical(key(content,kind));
    if(data==null) return {};
    if(data['schema']!=1 || data['contentKey']!=content || data['kind']!=kind ||
       data['profile']!=profile || data['assignments'] is! List)
      throw const FormatException('Invalid manual episode snapshot');
    final rows=<String,ManualEpisodeAssignment>{};
    for(final raw in data['assignments']) {
      final row=ManualEpisodeAssignment.fromJson(raw);
      row.validate(content,kind);
      if(rows.containsKey(row.key)) throw const FormatException('Duplicate manual episode');
      rows[row.key]=row;
    }
    return rows;
  }
  Future<void> save(String content,String kind,Map<String,ManualEpisodeAssignment> rows) async {
    for(final e in rows.entries) {
      e.value.validate(content,kind);
      if(e.key!=e.value.key) throw const FormatException('Manual episode key conflict');
    }
    // One atomic file replacement; no loop of per-episode preference writes.
    await storage.write(key(content,kind),{'schema':1,'contentKey':content,
      'kind':kind,'profile':profile,'assignments':rows.values.map((r)=>r.toJson()).toList()});
  }
}

/// Defaults/suggestions only. No assignment is created until the user saves.
int? suggestedEpisode(ShareFile f) {
  final parsed=EpisodicParser.parse(f,kind:'tv');
  if(parsed.episodes.length==1) return parsed.episodes.single;
  final explicit=RegExp(r'(?:\bS\d{1,2}[ ._-]*(?:EP?|Episode)[ ._-]*|\bEpisode[ ._-]*|第)(\d{1,3})(?:集|\b)',caseSensitive:false).firstMatch(f.name);
  if(explicit!=null){final n=int.parse(explicit[1]!);if(n>0)return n;}
  final stem=f.name.replaceFirst(RegExp(r'\.[a-z0-9]{1,5}$',caseSensitive:false),'');
  final bare=RegExp(r'^\d{1,3}$').firstMatch(stem);
  if(bare!=null) {final n=int.parse(stem);return n>0?n:null;}
  return null;
}

EpisodeProjection applyManualEpisodes(EpisodeSourceBinding binding,
    EpisodeProjection original, Iterable<ManualEpisodeAssignment> assignments) {
  final overrides={for(final a in assignments) a.key:a};
  if(overrides.isEmpty) return original;
  String key(int? s,int n)=>'${s ?? "unseasoned"}:$n';
  final units=<EpisodeUnit>[];
  for(final unit in original.units) {
    final l=unit.locator;
    if(l.episodes.isNotEmpty) {
      final remaining=l.episodes.where((n)=>!overrides.containsKey(key(l.season,n))).toList();
      if(remaining.length==l.episodes.length) {units.add(unit);continue;}
      if(remaining.isNotEmpty) units.add(EpisodeUnit(EpisodeLocator(
        confidence:l.confidence,scheme:l.scheme,reason:l.reason,season:l.season,
        episodes:remaining,date:l.date,issue:l.issue,part:l.part,variant:l.variant),unit.resources));
    } else if(l.scheme!='issue' || !overrides.containsKey(key(l.season,int.tryParse(l.issue ?? '') ?? -1))) {
      units.add(unit);
    }
  }
  final raw=original.raw.where((row) {
    if(!row.file.isVideo) return true;
    // An explicit user assignment can replace this bare numeric display slot;
    // this does not promote its automatic season/identity qualification.
    final stem=row.file.name.replaceFirst(RegExp(r'\.[a-z0-9]+$',caseSensitive:false),'');
    if(!RegExp(r'^\d{1,3}$').hasMatch(stem)) return true;
    return !overrides.containsKey(key(EpisodicParser.parentSeason(row.file.path),int.parse(stem)));
  }).toList();
  for(final a in overrides.values) {
    units.add(EpisodeUnit(EpisodeLocator(confidence:EpisodeConfidence.high,
      scheme:a.kind=='variety'?'issue':'episode',reason:'USER_SPECIFIED',season:a.season,
      episodes:a.kind=='variety'?const []:[a.episode],issue:a.kind=='variety'?'${a.episode}':null),
      [EpisodeSnapshotFile(a.file)],localKey:'manual:${a.key}'));
  }
  // Keep the rest of a bare-number directory visible. These are display-only
  // raw units, not new automatic episode/season identity claims.
  final displayedRaw=raw.where((r)=>r.file.isVideo).toList();
  for(final r in displayedRaw) {
    units.add(EpisodeUnit(const EpisodeLocator(confidence:EpisodeConfidence.unknown,
      scheme:'unknown',reason:'RAW_DISPLAY'),[r],localKey:'raw:${r.file.identity.id}'));
  }
  units.sort((a,b) {
    final season=(a.locator.season ?? -1).compareTo(b.locator.season ?? -1);
    if(season!=0)return season;
    final an=a.locator.episodes.firstOrNull ?? int.tryParse(a.locator.issue ?? '') ?? suggestedEpisode(a.resources.first.file) ?? 100000;
    final bn=b.locator.episodes.firstOrNull ?? int.tryParse(b.locator.issue ?? '') ?? suggestedEpisode(b.resources.first.file) ?? 100000;
    return an.compareTo(bn);
  });
  return EpisodeProjection(units,raw.where((r)=>!displayedRaw.contains(r)).toList());
}
