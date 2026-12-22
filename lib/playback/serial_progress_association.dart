import 'dart:convert';
import '../models/content_item.dart';
import 'episode_binding.dart';
import 'episodic_parser.dart';
import 'manual_episode_assignment.dart';
import 'movie_watch_state.dart';
import 'resource.dart';
import 'serial_mp3_eligibility.dart';
import 'serial_progress.dart';

/// Ephemeral identity evidence from already-present objects only. No I/O,
/// timers, refresh, persistent cache, projection mutation or media qualification.
class SerialProgressAssociation {
  final String profile;
  final ContentItem content;
  final EpisodeSourceBinding binding;
  final MovieWatchStateStore watch;
  final Set<String> _manualFiles;
  final List<EpisodeSnapshotFile> _snapshotRows;
  final Map<String,int> _episodes={};
  final Map<String,ShareFile> _files={};
  int? _season;
  bool _ready=false;

  SerialProgressAssociation({required this.profile,required this.content,
      required this.binding,required this.watch,
      required Iterable<EpisodeSourceBinding> knownBindings,
      Set<String> verifiedVideos=const {},Set<String> directoryMp3Candidates=const {},
      Set<String> manuallyAssignedFiles=const {}}):_manualFiles=Set.of(manuallyAssignedFiles),
        _snapshotRows=List.of(binding.snapshot) {
    if(!watch.serialProgressReadable || !_trustedWork || !binding.active || !binding.confirmed || binding.extracted ||
      !binding.complete || binding.kind!='tv' || binding.contentKey!=content.key ||
      binding.directoryFid.isEmpty) return;
    bool eligible(ShareFile f)=>f.isVideo || (f.name.toLowerCase().endsWith('.mp3') &&
      (verifiedVideos.contains(f.identity.id) || directoryMp3Candidate(f,directoryMp3Candidates)));
    final seasons=<int>{};
    void takeSeason(int? n){if(n!=null && n>0)seasons.add(n);}
    for(final key in watch.serialIdentityKeys(profile,content.key)) {
      try {final slot=jsonDecode(key)[3];if(slot is List && slot.length==5 && slot[0]=='episode' && slot[1] is int)takeSeason(slot[1]);}catch(_){}
    }
    for(final b in knownBindings) {
      if(identical(b,binding) || !b.confirmed || b.extracted || b.contentKey!=content.key || b.kind!='tv')continue;
      takeSeason(EpisodicParser.parentSeason(b.directoryPath));
      final knownSiblings=b.snapshot.map((r)=>r.file).toList();
      for(final row in b.snapshot) {
        if(!row.available || !row.file.isVideo)continue;
        final p=EpisodicParser.parse(row.file,showConfirmed:true,siblings:knownSiblings);
        if(p.structured)takeSeason(p.season);
      }
    }
    takeSeason(EpisodicParser.parentSeason(binding.directoryPath));
    final siblings=binding.snapshot.map((r)=>r.file).toList(),counts=<int,int>{};
    final bare=<String>{};
    // A complete direct directory is required; unknown candidates and duplicate
    // episode versions cannot silently become canonical progress identities.
    for(final row in binding.snapshot) {
      final f=row.file;
      if(f.directory || !eligible(f))continue;
      if(!row.available || f.accountOwned || f.parentId!=binding.directoryFid ||
          f.share.checkKey!=binding.share.checkKey || f.size<=0) return;
      final p=EpisodicParser.parse(f,showConfirmed:true,siblings:siblings,
        verifiedVideo:verifiedVideos.contains(f.identity.id),
        directoryMp3Eligible:directoryMp3Candidate(f,directoryMp3Candidates));
      if(p.scheme=='extra')continue;
      if(p.part!=null || p.variant!=null || p.scheme=='special' || p.episodes.length>1)return;
      int? n;
      if(p.structured && p.episodes.length==1 && ['episode','season_episode'].contains(p.scheme)) {
        n=p.episodes.single;takeSeason(p.season);
      } else {
        final stem=f.name.replaceFirst(RegExp(r'\.[^.]+$'),'');
        if(!RegExp(r'^\d{1,3}$').hasMatch(stem))return;
        n=suggestedEpisode(f);bare.add(f.identity.id);
      }
      if(n==null || n<1 || n>999)return;
      counts[n]=(counts[n] ?? 0)+1;
      if(counts[n]!=1 || _files.containsKey(f.identity.id))return;
      _episodes[f.identity.id]=n;_files[f.identity.id]=f;
    }
    if(seasons.length!=1 || seasons.single>99)return;
    final numbers=counts.keys.toSet();
    final sequence=numbers.any((n)=>numbers.contains(n+1) && numbers.contains(n+2));
    if(bare.isNotEmpty && !sequence)return;
    _season=seasons.single;_ready=true;
  }

  bool get _trustedWork {
    if(content.contentType!='tv')return false;
    final douban=content.providerIds['douban'],tmdb=content.providerIds['tmdb'];
    if(douban!=null && RegExp(r'^\d+$').hasMatch(douban) && content.key=='douban:$douban')return true;
    return tmdb!=null && RegExp(r'^\d+$').hasMatch(tmdb) &&
      (content.key=='tmdb:tv:$tmdb' || content.key=='tmdb:$tmdb');
  }

  SerialProgressContext resolve(SerialProgressContext original,ShareFile file) {
    if(!_ready || !watch.serialProgressReadable || !binding.active || !binding.confirmed || !binding.complete ||
        binding.snapshot.length!=_snapshotRows.length ||
        original.logical || _manualFiles.contains(file.identity.id) || original.profile!=profile || original.contentKey!=content.key ||
        original.kind!='tv' || original.bindingIdentity!=binding.identity)return original;
    for(var i=0;i<_snapshotRows.length;i++){if(!identical(binding.snapshot[i],_snapshotRows[i]))return original;}
    if(original.slot.length!=6 || original.slot[0]!='local' || original.slot[1]!=binding.identity ||
        original.slot[2]!=file.identity.id || original.slot[3]!=file.parentId ||
        original.slot[4]!=file.size || original.slot[5]!=file.modified?.toIso8601String())return original;
    final known=_files[file.identity.id],episode=_episodes[file.identity.id];
    if(known==null || episode==null || file.parentId!=known.parentId ||
        file.share.checkKey!=known.share.checkKey || file.size!=known.size ||
        file.modified!=known.modified || file.name!=known.name)return original;
    // Re-read authority, not a cached watched value: corrections take effect in
    // this very action and a legacy useful checkpoint is never hidden by aliasing.
    if(watch.serialRevision(original)>0 || watch.isSerialWatched(original) ||
        watch.getSerial(original)?.continuing==true)return original;
    return original.associateEpisode(expectedLocalKey:original.key,season:_season!,episode:episode);
  }
}
