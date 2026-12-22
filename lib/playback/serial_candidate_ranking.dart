import 'serial_mp3_eligibility.dart';
import 'episode_binding.dart';
import 'episodic_parser.dart';
import 'resource.dart';

bool candidateNeedsLocalVideoProof(ShareFile file)=>!file.directory && !file.isVideo &&
    !RegExp(r'\.(zip|rar|7z|srt|ass|ssa|vtt|jpg|jpeg|png|webp|nfo|txt)$',caseSensitive:false).hasMatch(file.name);

/// Presentation evidence only. No fetching, media probing or binding writes.
class SerialCandidateEvidence {
  final Set<String> provenVideos, playedResources, directoryMp3Candidates;
  const SerialCandidateEvidence({this.provenVideos=const {},this.playedResources=const {},this.directoryMp3Candidates=const {}});
}

class SerialCandidateRank {
  final EpisodeSourceBinding binding;
  final int form, coherence, coverage, sizeBand, stable;
  final bool recommendable;
  const SerialCandidateRank(this.binding,this.form,this.coherence,
      this.coverage,this.sizeBand,this.stable,this.recommendable);
}

SerialCandidateRank rankSerialCandidate(EpisodeSourceBinding b, SerialCandidateEvidence evidence) {
  final seen=<String>{}, seenVersions=<String>{};
  final videos=<ShareFile>[];
  var archives=0;
  for(final row in b.snapshot.where((r)=>r.available)) {
    final f=row.file;
    if(f.directory || !seen.add(f.identity.id)) continue;
    if(RegExp(r'\.(zip|rar|7z)$',caseSensitive:false).hasMatch(f.name)){archives++;continue;}
    if(!f.isVideo && !evidence.provenVideos.contains(f.identity.id) && !directoryMp3Candidate(f,evidence.directoryMp3Candidates)) continue;
    final locator=EpisodicParser.parse(f,kind:'tv',verifiedVideo:evidence.provenVideos.contains(f.identity.id),directoryMp3Eligible:directoryMp3Candidate(f,evidence.directoryMp3Candidates));
    if(locator.scheme=='extra' || locator.variant!=null || locator.part!=null) continue;
    // Exact duplicate version only; same filename in a different parent may
    // represent a different season and must not be blindly merged.
    final version='${f.parentId}:${f.name.toLowerCase()}:${f.size}';
    if(seenVersions.add(version)) videos.add(f);
  }
  final seasons=<String,Set<int>>{}, unnumbered=<String,int>{};
  final representatives=<String,ShareFile>{};
  for(final f in videos) {
    final loc=EpisodicParser.parse(f,kind:'tv',verifiedVideo:evidence.provenVideos.contains(f.identity.id),directoryMp3Eligible:directoryMp3Candidate(f,evidence.directoryMp3Candidates));
    if(loc.structured && loc.episodes.length==1) {
      // Chinese series need no fabricated season. Deduplicate explicit episode
      // numbers within the same directory; distinct seasonal folders stay apart.
      final cohort=loc.season==null ? 'unseasoned:${f.parentId}' : 'season:${loc.season}';
      seasons.putIfAbsent(cohort,()=>{}).add(loc.episodes.single);
      representatives.putIfAbsent('$cohort:${loc.episodes.single}',()=>f);
    } else {
      final parentSeason=EpisodicParser.parentSeason(f.path);
      final group=parentSeason==null ? f.parentId : 'season:$parentSeason';
      unnumbered[group]=(unnumbered[group] ?? 0)+1;
      representatives[f.identity.id]=f;
    }
  }
  var coverage=0,coherence=0;
  for(final episodes in seasons.values) {
    final max=episodes.reduce((a,b)=>a>b?a:b);
    final consistent=episodes.contains(1) && episodes.length/max>=.8 ? 2 : 1;
    if(episodes.length>coverage || episodes.length==coverage && consistent>coherence) {
      coverage=episodes.length;coherence=consistent;
    }
  }
  if(coverage==0 && unnumbered.isNotEmpty) coverage=unnumbered.values.reduce((a,b)=>a>b?a:b);
  final sizes=representatives.values.where((f)=>f.size>0).map((f)=>f.size).toList()..sort();
  final median=sizes.isEmpty ? 0 : sizes[sizes.length~/2];
  // Bytes are only a weak tie-break within comparable coverage, never a claim
  // of measured resolution/bitrate. A single giant episode cannot dominate.
  final sizeBand=median==0 ? 1 : median<100000000 ? 0 : median<500000000 ? 1 : median<2500000000 ? 2 : 3;
  final form=videos.isNotEmpty ? 2 : archives>0 ? 1 : 0;
  final stable=videos.any((f)=>evidence.playedResources.contains(f.identity.id)) ? 1 : 0;
  return SerialCandidateRank(b,form,coherence,coverage,sizeBand,stable,
      b.complete && coverage>=2 && form==2);
}

List<SerialCandidateRank> orderSerialCandidates(List<EpisodeSourceBinding> input,
    {SerialCandidateEvidence evidence=const SerialCandidateEvidence()}) {
  final order={for(var i=0;i<input.length;i++) input[i].identity:i};
  final rows=input.map((b)=>rankSerialCandidate(b,evidence)).toList();
  rows.sort((a,b){
    for(final comparison in [b.form.compareTo(a.form),b.coverage.compareTo(a.coverage),
        b.coherence.compareTo(a.coherence),b.sizeBand.compareTo(a.sizeBand),
        b.stable.compareTo(a.stable)]) {
      if(comparison!=0) return comparison;
    }
    return order[a.binding.identity]!.compareTo(order[b.binding.identity]!);
  });
  return rows;
}
