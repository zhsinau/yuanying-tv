import 'package:flauncher/models/content_item.dart';
import 'v241_context.dart';
import 'package:flauncher/playback/context_qualification.dart' show Qualification;
import 'package:flauncher/playback/candidate_qualification.dart' show CandidateDisposition;
import 'package:flauncher/playback/resource.dart';

/// Display evidence never upgrades automatic identity confidence.
class V241CandidateQualification {
 static bool sourceMatches(ContentItem movie,String source)=>V241Qualifier.titles(movie).any((t)=>V241Qualifier.titleMatch(t,source));
 static int physicalMain(ShareFile f,List<ShareFile> siblings){
  if(!f.isVideo)return 0;
  final sizes=siblings.where((v)=>v.isVideo).map((v)=>v.size).toList()..sort();
  return 20+(f.duration>=3600?50:f.duration>=1800?20:0)+(f.size>=1000000000?15:0)+(sizes.isNotEmpty&&f.size>=sizes.last*.85?15:0);
 }
 static CandidateDisposition classify(ContentItem movie,ShareFile f,List<ShareFile> siblings,Qualification q,{Iterable<double> confirmedDurations=const []}) {
  final parts=f.path.split('/').where((s)=>s.isNotEmpty).toList();final near=parts.skip(parts.length>1?parts.length-2:0).join('/');
  Set<int> ys=V241Qualifier.years(f.name);
  if(ys.isEmpty)for(final p in parts.reversed.skip(1)){ys=V241Qualifier.years(p);if(ys.isNotEmpty)break;}
  final year=int.tryParse(movie.year)??0;
  final targetSeries=V241Qualifier.series('${movie.title} ${movie.originalTitle}'),localSeries=V241Qualifier.series(near);
  if(!f.isVideo||physicalMain(f,siblings)<85||ys.isNotEmpty&&!ys.contains(year)||
    targetSeries.isNotEmpty&&localSeries.isNotEmpty&&targetSeries.intersection(localSeries).isEmpty||
    V241Qualifier.extras.hasMatch(near)||V241Qualifier.badCapture.hasMatch(near)||V241Qualifier.version.hasMatch(near)||
    RegExp(r'\bS\d{1,2}E\d{1,3}\b|第\s*\d+\s*集|\d+集全',caseSensitive:false).hasMatch(f.path)||
    V241Qualifier.foreignTitleConflict(movie,f)||V241Qualifier.badSource.hasMatch(f.share.name))return CandidateDisposition.rejected;
  if(q.confirmed)return CandidateDisposition.confirmed;
  if(!sourceMatches(movie,f.share.name))return CandidateDisposition.rejected;
  // This is frozen PROBABLE evidence, not a new auto-confirm threshold.
  if(q.identity>=V241Qualifier.probableIdentity)return CandidateDisposition.suspected;
  final durations=[...confirmedDurations,if(movie.runtimeMinutes!=null) movie.runtimeMinutes!*60.0];
  if(durations.any((d)=>d>=3600&&(f.duration-d).abs()<=90&&(f.duration-d).abs()<=d*.015))return CandidateDisposition.suspected;
  return CandidateDisposition.rejected;
 }
}
