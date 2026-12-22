import 'search_trace.dart';
/// Per-operation bounded diagnostics. Values are counts/timings, never URLs or credentials.
class PreparationMetrics {
 final String work; final clock=Stopwatch()..start();
 int emitted=0, dropped=0;
 final _critical=<String>{};
 PreparationMetrics(String key):work=searchShareKey(key);
 void mark(String phase,[Map<String,Object?> values=const{}]) {
  if(const {'early_dv_found','early_prepare_queued','target_playable','cloud_saved','archive_extracted'}.contains(phase)){if(!_critical.add(phase))return;}
  else if(emitted++>=128){dropped++;return;}
  searchTrace('prepareTimeline',{'work':work,'phase':phase,'elapsedMs':clock.elapsedMilliseconds,...values});
 }
 void finish(Map<String,Object?> values){searchTrace('prepareTimeline',{'work':work,'phase':'discovery_end','elapsedMs':clock.elapsedMilliseconds,'dropped':dropped,...values});}
}
