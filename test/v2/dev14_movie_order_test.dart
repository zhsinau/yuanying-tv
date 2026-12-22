import 'package:flutter_test/flutter_test.dart';
import 'package:flauncher/playback/movie_session.dart';
import 'package:flauncher/playback/context_qualification.dart';
import 'package:flauncher/playback/resource.dart';
import 'package:flauncher/playback/local_range_proxy.dart';
ShareFile file(String id,int size)=>ShareFile(share:const ShareCandidate(shareId:'film',name:'film'),id:id,parentId:'0',name:'film.$id.mkv',size:size,duration:7200);
VerifiedMovieResource movie(String id,int bytes,String range,{int resolution=2160}){
 final f=file(id,bytes),q=Qualification(100,100,'CONFIRMED','HQ-A',100,resolution,null,[range,'HEVC'],[]);
 return VerifiedMovieResource(f,q,ResolvedMedia(file:f,upstream:Uri.https('example.invalid','/media'),headers:{},refresh:(_)=>throw StateError('unused')));
}
void main(){
 test('movie target is a deterministic total order; DV before HDR, size breaks equal range; >60GB remains eligible',(){
 final rows=[movie('hdr',17300000000,'HDR'),movie('dv',17400000000,'DV'),movie('dvlarge',59000000000,'DV'),movie('oversize',70000000000,'DV'),movie('sdr',58000000000,'SDR')];
 for(final a in rows)for(final b in rows){expect(MovieSession.compare(a,b).sign,-MovieSession.compare(b,a).sign);for(final c in rows){if(MovieSession.compare(a,b)>0&&MovieSession.compare(b,c)>0)expect(MovieSession.compare(a,c),greaterThan(0));}}
 for(var rotation=0;rotation<rows.length;rotation++){
 final values=[...rows.skip(rotation),...rows.take(rotation)]..sort((a,b)=>MovieSession.compare(b,a));
 expect(values.map((r)=>r.file.id),['dvlarge','dv','hdr','sdr','oversize']);
 }
 expect(MovieSession.compare(movie('60',60000000000,'DV'),movie('61',60000000001,'DV')),greaterThan(0));
 final oversized=[movie('over61',61000000000,'HDR'),movie('over70',70000000000,'DV')]..sort((a,b)=>MovieSession.compare(b,a));expect(oversized.first.file.id,'over70');
 });
 test('resolution remains prior to size and unknown size does not outrank known target',(){
 expect(MovieSession.compare(movie('4k',1000000000,'HDR'),movie('1080',50000000000,'DV',resolution:1080)),greaterThan(0));
 expect(MovieSession.compare(movie('known',17300000000,'HDR'),movie('unknown',0,'DV')),greaterThan(0));
 });
 test('60GB target never promotes a known low-quality encode over a high-quality over-target film',(){
 final tiny=file('tiny',100000000),large=movie('large',70000000000,'DV');
 final low=VerifiedMovieResource(tiny,const Qualification(100,100,'CONFIRMED','HQ-C',30,2160,null,['DV'],[]),ResolvedMedia(file:tiny,upstream:Uri.https('example.invalid','/tiny'),headers:{},refresh:(_)=>throw StateError('unused')));
 expect(MovieSession.compare(large,low),greaterThan(0));
 });}
