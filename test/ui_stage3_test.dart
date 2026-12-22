import 'dart:io';
import 'dart:ui' as ui;
import 'package:flutter/rendering.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:flauncher/models/content_item.dart';
import 'package:flauncher/providers/discovery_service.dart';
import 'package:flauncher/providers/personalization.dart';
import 'package:flauncher/providers/watchlist.dart';
import 'package:flauncher/playback/playback_controller.dart';
import 'package:flauncher/playback/movie_watch_state.dart';
import 'package:flauncher/widgets/discovery_widgets.dart';
import 'package:flauncher/widgets/movie_playback_actions.dart';
import 'package:flauncher/widgets/detail_panel.dart';
import 'package:flauncher/playback/episode_binding.dart';
import 'package:flauncher/playback/serial_content_controller.dart';
import 'package:flauncher/widgets/serial_content_page.dart';
import 'v2/v244_episodic_test.dart' as f;
import 'v2/discovery_and_focus_test.dart' show PendingPanSou, PendingMovieSources;
class NoopMetadata extends DiscoveryService {
  @override Future<ContentItem> enrich(ContentItem m) async => m;
  @override Future<ContentItem> detail(ContentItem m) async => m;
  @override Future<ContentItem> trailerDetail(ContentItem m) async => m;
}
void main(){
  for(final trailer in [false,true]) {
    testWidgets('Movie default primary; poster trailer focus and return $trailer',(tester)async{
      SharedPreferences.setMockInitialValues({});final prefs=await SharedPreferences.getInstance();
      final watch=MovieWatchStateStore(prefs),people=Personalization(prefs),source=PendingPanSou();
      final control=PlaybackController(prefs,watch,movieSources:PendingMovieSources(source));
      final wants=WatchlistStore(prefs,watch);
      var launches=0;
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(const MethodChannel('ltv/content'),(call)async{if(call.method=='openYouTubeContent') launches++;return null;});
      final m=ContentItem(id:'fixture',isTv:false,title:'Film',overview:'Synopsis',date:'2026',providerIds:trailer?{'youtubeTrailer':'real-fixture-id'}:{});
      await tester.pumpWidget(MultiProvider(providers:[ChangeNotifierProvider.value(value:watch),ChangeNotifierProvider.value(value:people),ChangeNotifierProvider.value(value:control),ChangeNotifierProvider.value(value:wants),ChangeNotifierProvider<DiscoveryService>(create:(_)=>NoopMetadata())],
        child:MaterialApp(theme:ThemeData.dark(),home:MediaDetails(media:m,loadDetail:(i)async=>i))));
      await tester.pump();await tester.pump(const Duration(milliseconds:200));
      expect(FocusManager.instance.primaryFocus!.debugLabel,'Details primary play');
      expect(find.text('＋ 加入想看'),findsNothing); // Pending is not confirmed empty.
      if(trailer){
        final poster=FocusManager.instance.primaryFocus!.nearestScope!.descendants.firstWhere((n)=>n.debugLabel=='Details poster trailer');poster.requestFocus();await tester.pump();
        expect(find.text('观看预告片'),findsOneWidget);
        await tester.sendKeyEvent(LogicalKeyboardKey.enter);await tester.pump();
        expect(launches,1);expect(poster.hasFocus,isTrue);
      }else{
        expect(FocusManager.instance.primaryFocus!.nearestScope!.descendants.any((n)=>n.debugLabel=='Details poster trailer'),isFalse);
      }
      expect(find.byType(DetailPanel),findsOneWidget);expect(find.text('返回'),findsNothing);expect(tester.takeException(),isNull);
      if(!trailer) {
        final boundary=find.byType(RepaintBoundary).first;
        final render=tester.renderObject<RenderRepaintBoundary>(boundary);
        await tester.runAsync(()async {
          final image=await render.toImage(pixelRatio:1);
          final bytes=await image.toByteData(format:ui.ImageByteFormat.png);
          await File('../research/ui_implementation/movie_detail_preview.png').writeAsBytes(bytes!.buffer.asUint8List());
          image.dispose();
        });
      }
      await tester.pumpWidget(const SizedBox());control.dispose();watch.dispose();people.dispose();wants.dispose();
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(const MethodChannel('ltv/content'),null);
    });
  }
  testWidgets('Shared serial action row defaults library, no Back button, grid returns action',(tester)async{
    SharedPreferences.setMockInitialValues({});final prefs=await SharedPreferences.getInstance();
    final b=f.binding(files:[f.file('S01E01.mp4'),f.file('S01E02.mp4')]);b.confirmed=true;b.active=true;
    final store=EpisodeBindingStore(prefs);await store.save(f.show.key,[b]);
    final c=SerialContentController(f.show,store,search:(_,__)async=>[],read:(_,__,___,____)async=>SerialDirectoryListing(b.snapshot.map((r)=>r.file).toList()));
    final library=FocusNode(),above=FocusNode();
    await tester.pumpWidget(MaterialApp(home:Scaffold(body:SerialContentPage(content:f.show,embedded:true,detailPresentation:true,controller:c,startController:false,playFile:(_)async{},libraryFocus:library,aboveFocus:above,onLibrarySearch:(){}))));
    await tester.pumpAndSettle();library.requestFocus();await tester.pump();expect(library.hasFocus,isTrue);expect(find.text('返回'),findsNothing);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);await tester.pumpAndSettle();
    await tester.binding.handlePopRoute();await tester.pumpAndSettle();expect(FocusManager.instance.primaryFocus!.context,isNotNull);expect(FocusManager.instance.primaryFocus!.debugLabel,'Serial more');
    expect(tester.takeException(),isNull);await tester.pumpWidget(const SizedBox());c.dispose();library.dispose();above.dispose();
  });

}
