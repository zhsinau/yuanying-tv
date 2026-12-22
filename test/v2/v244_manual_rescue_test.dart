import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flauncher/playback/manual_media_probe.dart';
import 'package:flauncher/playback/local_range_proxy.dart';
import 'package:flauncher/playback/pansou.dart';
import 'package:flauncher/playback/resource.dart';
import 'package:flauncher/playback/archive_rescue.dart';
import 'package:flauncher/models/content_item.dart';
import 'package:flauncher/playback/context_qualification.dart';
import 'package:flauncher/playback/episode_binding.dart';
import 'package:flauncher/widgets/serial_manual_rescue.dart';
import 'package:flauncher/widgets/serial_content_page.dart';
import 'package:flauncher/widgets/tv_tile.dart';
import 'package:flauncher/playback/serial_content_controller.dart';
import 'final_resolver_test.dart' as fixtures;
import 'v244_episodic_test.dart' as serial;

List<int> box(String type, List<int> body) {
  final n = body.length + 8;
  return [n>>24&255,n>>16&255,n>>8&255,n&255,...type.codeUnits,...body];
}
List<int> moov(String handler) => box('trak',box('mdia',box('hdlr',[...List.filled(8,0),...handler.codeUnits,...List.filled(8,0)])));
class RealHttp extends HttpOverrides {}
class EpisodicArchive extends fixtures.ArchiveApi {
  @override
  Future<Map<String,dynamic>> archiveApi(String path,Cancellation t,
      {Map<String,dynamic>? body,Map<String,String> params=const {}}) async {
    if (path == 'archive/preview_tree') return {'data':{
      'finish':true,'total_file_count':2,'total_file_size':6000000000,
      'file_list':[{'file_name':'S01E01.mp4'},{'file_name':'S01E02.mp4'}]}};
    return super.archiveApi(path,t,body:body,params:params);
  }
}
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('video proof requires valid trak/mdia video handler, audio and planted bytes fail', () {
    expect(ManualMediaProbe.mp4Video(moov('vide')),true);
    expect(ManualMediaProbe.mp4Video(moov('soun')),false);
    expect(ManualMediaProbe.mp4Video(box('free',moov('vide'))),false);
    expect(ManualMediaProbe.mp4Video([1,2,3,...moov('vide')]),false);
    // EBML -> Segment -> Tracks -> TrackEntry -> TrackType.
    final video = [0x1a,0x45,0xdf,0xa3,0x80,0x18,0x53,0x80,0x67,0x8a,
      0x16,0x54,0xae,0x6b,0x85,0xae,0x83,0x83,0x81,1];
    expect(ManualMediaProbe.mkvVideo(video),true);
    expect(ManualMediaProbe.mkvVideo([...video.take(video.length-1),2]),false);
    expect(ManualMediaProbe.zip([80,75,3,4]),true);
    expect(ManualMediaProbe.zip([73,68,51,0]),false);
  });
  test('bounded HTTP probe skips mdat to obtain actual video track, audio rejects', () => HttpOverrides.runWithHttpOverrides(() async {
    for (final h in ['vide','soun']) {
      final data = [...box('ftyp',[... 'isom'.codeUnits,0,0,0,0]),
        ...box('mdat',List.filled(5000,0)),...box('moov',[...box('free',List.filled(3*1024*1024,0)),...moov(h)])];
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4,0);
      var traffic = 0;
      server.listen((r) async {
        final m = RegExp(r'bytes=(\d+)-(\d+)').firstMatch(r.headers.value('range')!)!;
        final start=int.parse(m[1]!),end=int.parse(m[2]!); traffic+=end-start+1;
        r.response.statusCode=206;
        r.response.headers.set('Content-Range','bytes $start-$end/${data.length}');
        r.response.add(data.sublist(start,end+1)); await r.response.close();
      });
      final f = ShareFile(share:serial.share,id:h,parentId:'p',name:'01.mp3',size:data.length);
      final media = ResolvedMedia(file:f,upstream:Uri.parse('http://127.0.0.1:${server.port}/media'),headers:{},refresh:(_) => throw StateError('unused'));
      try {
        if (h == 'vide') expect(await ManualMediaProbe.inspect(media,Cancellation()),'MP4');
        else await expectLater(ManualMediaProbe.inspect(media,Cancellation()),throwsA(isA<PlaybackFailure>()));
        expect(traffic,lessThan(4500));
      } finally { await server.close(force:true); }
    }
  }, RealHttp()));
  test('verified identity projection does not promote sibling MP3 or changed fid', () {
    final f=serial.file('S01E13.mp3',id:'one'), sibling=serial.file('S01E14.mp3',id:'two');
    final b=serial.binding(confirmed:true,files:[f,sibling]);
    final p=EpisodeProjection.fromBinding(b,verifiedVideos:{f.identity.id});
    expect(p.units.single.locator.episodes,[13]); expect(p.raw.single.file.id,'two');
    expect(EpisodeProjection.fromBinding(b,verifiedVideos:{'old-fid'}).units,isEmpty);
  });
  test('manual proof cache is per stable identity and metadata; equal names are not equal fids', () {
    final f=serial.file('S01E13.mp3',id:'one');
    final d={'name':f.name,'size':f.size,'parent':f.parentId,'modified':null,'container':'MP4'};
    expect(manualVideoProofMatches(d,f,loadedKey:manualVideoKey(f)),true);
    expect(manualVideoProofMatches({...d,'container':'ZIP'},f,loadedKey:manualVideoKey(f)),false);
    expect(manualVideoProofMatches({...d,'size':1},f,loadedKey:manualVideoKey(f)),false);
    expect(manualVideoProofMatches({...d,'name':'renamed.mp3'},f,loadedKey:manualVideoKey(f)),false);
    final other=serial.file(f.name,id:'two');
    expect(manualVideoKey(f),isNot(manualVideoKey(other)));
    final p=EpisodeProjection.fromBinding(serial.binding(confirmed:true,files:[serial.file('S01E13.mp4',id:'one'),serial.file('S01E13.mp4',id:'two')]));
    expect(p.units.single.resources.length,2);
  });
  test('batch scope contains only current-directory ZIP identities, permits22, rejects partial and oversized', () {
    final rows=[for(var i=0;i<22;i++) serial.file('same.zip',id:'zip$i'),
      serial.file('video.mp4'),serial.file('folder.zip',directory:true),
      ShareFile(share:serial.share,id:'outside',parentId:'other',name:'outside.zip',size:123)];
    final b=serial.binding(files:rows);
    expect(currentDirectoryZips(b).length,22);
    b.snapshot=[...b.snapshot,EpisodeSnapshotFile(rows.first)];
    expect(currentDirectoryZips(b).length,22);
    b.complete=false; expect(()=>currentDirectoryZips(b),throwsA(isA<PlaybackFailure>()));
    b.complete=true; b.snapshot=[for(var i=0;i<25;i++) EpisodeSnapshotFile(serial.file('$i.zip',id:'$i'))];
    expect(currentDirectoryZips(b),hasLength(25));
    expect(currentDirectoryZips(b).map((f)=>f.identity.id).toSet(),hasLength(25));
  });
  test('serial preview opt-in permits episodes; original movie gate remains', () async {
    await ContextQualifier.load();
    final tv = ContentItem(id:'tv',title:fixtures.movie.title,originalTitle:'',isTv:true,overview:'',date:'2026');
    final api=EpisodicArchive(),storage=fixtures.Memory();
    final files=await ArchiveRescue(api,storage).rescue(tv,fixtures.archive,Cancellation(),manualSelection:true,serialSelection:true);
    expect(files,isNotEmpty);
    expect(api.calls.where((c)=>c=='share/sharepage/save').length,1);
    await ArchiveRescue(api,storage).rescue(tv,fixtures.archive,Cancellation(),manualSelection:true,serialSelection:true);
    expect(api.calls.where((c)=>c=='share/sharepage/save').length,1);
    expect(api.calls.where((c)=>c=='archive/unarchive').length,1);
    await expectLater(ArchiveRescue(EpisodicArchive(),fixtures.Memory()).rescue(fixtures.movie,fixtures.archive,Cancellation()),throwsA(isA<PlaybackFailure>()));
    final selectedMovie=await ArchiveRescue(EpisodicArchive(),fixtures.Memory()).rescue(fixtures.movie,fixtures.archive,Cancellation(),manualSelection:true,serialSelection:true);
    expect(selectedMovie,isNotEmpty);expect(selectedMovie.every((f)=>f.accountOwned && f.id.isNotEmpty),true);
  });
  testWidgets('detail operation area orders library before resource while keeping selector', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final store=EpisodeBindingStore(await SharedPreferences.getInstance());
    await store.save(serial.show.key,[serial.binding(confirmed:true,active:true,files:[serial.file('S01E13.mp4')])]);
    final c=SerialContentController(serial.show,store,search:(_,__) async => [],read:(_,__,___,____) async => SerialDirectoryListing([serial.file('S01E13.mp4')]));
    var library=false;
    await tester.pumpWidget(MaterialApp(home:Scaffold(body:SizedBox(height:250,child:SerialContentPage(content:serial.show,controller:c,
        embedded:true,playFile:(_) async {},onLibrarySearch:() => library=true)))));
    await tester.pumpAndSettle();
    expect(find.text('13'),findsOneWidget);
    expect(tester.getCenter(find.text('片库查找')).dx,lessThan(tester.getCenter(find.text('寻找 / 选择资源')).dx));
    await tester.tap(find.text('片库查找')); expect(library,true);
    await tester.pumpWidget(const SizedBox()); c.dispose();
  });
  testWidgets('remote long press ZIP opens explicit one/all menu; BACK cancels without submitting', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final store=EpisodeBindingStore(await SharedPreferences.getInstance());
    final zip=serial.file('第1期.zip');
    final c=SerialContentController(serial.show,store,search:(_,__) async => [],read:(_,__,___,____) async => SerialDirectoryListing([zip]));
    c.current=serial.binding(files:[zip]); c.raw=true;
    await tester.pumpWidget(MaterialApp(home:SerialContentPage(content:serial.show,controller:c,startController:false,playFile:(_) async {})));
    await tester.pumpAndSettle();
    final tile=tester.widget<TvTile>(find.byKey(ValueKey('raw:${zip.identity.id}')));
    tile.focusNode!.requestFocus(); await tester.pump();
    await tester.sendKeyDownEvent(LogicalKeyboardKey.select); await tester.pump(const Duration(milliseconds:600));
    await tester.sendKeyUpEvent(LogicalKeyboardKey.select); await tester.pumpAndSettle();
    expect(find.text('仅转存并解压此文件'),findsOneWidget);
    expect(find.text('转存并解压当前目录全部 ZIP'),findsOneWidget);
    await tester.binding.handlePopRoute(); await tester.pumpAndSettle();
    expect(find.text('取消'),findsNothing); expect(find.byKey(ValueKey('raw:${zip.identity.id}')),findsOneWidget);
    await tester.pumpWidget(const SizedBox()); c.dispose();
  });
}
