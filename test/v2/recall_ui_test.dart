import 'package:flauncher/playback/serial_progress.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:flauncher/models/content_item.dart';
import 'package:flauncher/playback/movie_session.dart';
import 'package:flauncher/playback/playback_controller.dart';
import 'package:flauncher/playback/movie_watch_state.dart';
import 'package:flauncher/playback/context_qualification.dart';
import 'package:flauncher/playback/local_range_proxy.dart';
import 'package:flauncher/providers/personalization.dart';
import 'package:flauncher/providers/discovery_service.dart';
import 'package:flauncher/widgets/movie_playback_actions.dart';
import 'package:flauncher/widgets/discovery_widgets.dart';
import 'package:flauncher/playback/resource.dart';
import 'recall_session_test.dart' show m,TestQuark,TestSources,TestBytes,MemoryStorage;
class UiSession extends MovieSession{
 int deepStarts=0,retries=0;
 UiSession():super('ui',m,TestQuark(),TestSources(),TestBytes(),MemoryStorage());
 @override void moreResources(){deepStarts++;notifyListeners();}
 @override void retry(){retries++;loading=true;notifyListeners();}
}
class UiPlayback extends PlaybackController{
 final UiSession current=UiSession();
 UiPlayback(super.preferences,super.watch);
 @override MovieSession openMovie(ContentItem item)=>current;
  @override MovieSession openMovieIdle(ContentItem item)=>openMovie(item);
 @override void leaveMovie(MovieSession s)=>s.dispose();
 @override Future<void> play(ShareFile file,{ContentItem? movie,String? profileId,ResolvedMedia? preparedMedia, SerialProgressContext? serialProgress})async{}
}
class CachedDetails extends DiscoveryService{
 final ContentItem stale;int details=0;
 CachedDetails(this.stale);
 @override List<ContentItem> get items=>[stale];
 @override Future<ContentItem> detail(ContentItem item)async{details++;return ContentItem.fromJson({...item.toJson(),'trustedAliases':['血爱杀手','My Dearest Assassin']});}
}
void main(){
 testWidgets('suspected-only amber primary action opens suspected section by one remote click; no red empty state',(tester)async{
  SharedPreferences.setMockInitialValues({});final prefs=await SharedPreferences.getInstance();final watch=MovieWatchStateStore(prefs),people=Personalization(prefs),p=UiPlayback(prefs,MovieWatchStateStore(prefs));
  final f=TestQuark().file(const ShareCandidate(shareId:'share2',name:'给阿嬷的情书'));p.current.suspected.add(SuspectedMovieResource(f,const Qualification(75,100,'PROBABLE','HQ-A',100,2160,26,['HDR'],[])));
  await tester.pumpWidget(MultiProvider(providers:[ChangeNotifierProvider<PlaybackController>.value(value:p),ChangeNotifierProvider.value(value:watch),ChangeNotifierProvider.value(value:people)],child:const MaterialApp(home:Scaffold(body:MoviePlaybackActions(movie:m)))));await tester.pump();
  expect(find.text('发现 1 个疑似资源 · 继续搜索中'),findsOneWidget);expect(find.text('查看资源'),findsOneWidget);expect(find.text('未找到资源'),findsNothing);
  await tester.sendKeyEvent(LogicalKeyboardKey.enter);await tester.pump(const Duration(milliseconds:300));expect(find.text('可能匹配 · 1 个分享'),findsOneWidget);expect(find.text('疑似匹配 · 选择后验证播放'),findsOneWidget);expect(p.current.deepStarts,1);expect(find.text('重新搜索'),findsOneWidget);
  Navigator.of(tester.element(find.text('更多资源').last)).pop();await tester.pump(const Duration(milliseconds:300));p.current.loading=false;p.current.notifyListeners();await tester.pump();expect(find.text('发现 1 个疑似资源'),findsOneWidget);expect(find.text('未找到资源'),findsNothing);
  final media=ResolvedMedia(file:f,upstream:Uri.https('example.invalid','/test'),headers:{},refresh:(_)=>throw StateError('unused'));final confirmed=VerifiedMovieResource(f,const Qualification(100,100,'CONFIRMED','HQ-A',100,2160,26,['HDR'],[]),media);p.current.resources.add(confirmed);p.current.defaultResource=confirmed;p.current.locked=true;p.current.notifyListeners();await tester.pump();expect(find.text('播放'),findsOneWidget);expect(find.text('查看资源'),findsNothing);expect(p.current.suspected,isNotEmpty);
  await tester.pumpWidget(const SizedBox());p.dispose();people.dispose();watch.dispose();
 });
 testWidgets('identity-confirmed pending bytes has its own label and is not advertised playable',(tester)async{
  SharedPreferences.setMockInitialValues({});final prefs=await SharedPreferences.getInstance();final watch=MovieWatchStateStore(prefs),people=Personalization(prefs),p=UiPlayback(prefs,MovieWatchStateStore(prefs));
  final f=TestQuark().file(const ShareCandidate(shareId:'share2',name:'给阿嬷的情书'));
  p.current.suspected.add(SuspectedMovieResource(f,const Qualification(90,100,'CONFIRMED','HQ-A',100,2160,26,['HDR'],[])));
  p.current.loading=false;
  await tester.pumpWidget(MultiProvider(providers:[ChangeNotifierProvider<PlaybackController>.value(value:p),ChangeNotifierProvider.value(value:watch),ChangeNotifierProvider.value(value:people)],child:const MaterialApp(home:Scaffold(body:MoviePlaybackActions(movie:m)))));await tester.pump();
  expect(find.text('发现已确认片源 · 待播放验证'),findsOneWidget);expect(find.text('播放'),findsNothing);
  await tester.tap(find.text('更多资源'));await tester.pump(const Duration(milliseconds:300));
  expect(find.text('身份已确认 · 待播放验证'),findsOneWidget);
  expect(find.text('已确认匹配 · 选择后验证播放'),findsOneWidget);
  expect(find.text('疑似匹配 · 选择后验证播放'),findsNothing);
  await tester.pumpWidget(const SizedBox());p.dispose();people.dispose();watch.dispose();
 });
 testWidgets('TMDB detail refresh enriches aliases even while cached list remains stale',(tester)async{
  await tester.runAsync(ContextQualifier.load);SharedPreferences.setMockInitialValues({});final prefs=await SharedPreferences.getInstance();final watch=MovieWatchStateStore(prefs),people=Personalization(prefs),p=UiPlayback(prefs,MovieWatchStateStore(prefs));final target=ContentItem.fromJson({...m.toJson(),'title':'我的挚爱杀手','providerIds':{'tmdb':'1630423'}}),service=CachedDetails(ContentItem.fromJson({...m.toJson(),'title':'我的挚爱杀手','providerIds':{'tmdb':'1630423'}}));
  await tester.pumpWidget(MultiProvider(providers:[ChangeNotifierProvider<PlaybackController>.value(value:p),ChangeNotifierProvider.value(value:watch),ChangeNotifierProvider.value(value:people),ChangeNotifierProvider<DiscoveryService>.value(value:service)],child:MaterialApp(home:MediaDetails(media:target))));await tester.pump();expect(service.details,1);final actions=tester.widget<MoviePlaybackActions>(find.byType(MoviePlaybackActions));expect(actions.movie.trustedAliases,contains('血爱杀手'));await tester.pump();expect(tester.widget<MoviePlaybackActions>(find.byType(MoviePlaybackActions)).movie.trustedAliases,contains('血爱杀手'));await tester.pumpWidget(const SizedBox());p.dispose();people.dispose();watch.dispose();service.dispose();
 });
}
