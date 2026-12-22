import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:flauncher/models/content_item.dart';
import 'package:flauncher/playback/context_qualification.dart';
import 'package:flauncher/playback/movie_session.dart';
import 'package:flauncher/playback/movie_watch_state.dart';
import 'package:flauncher/playback/playback_controller.dart';
import 'package:flauncher/providers/personalization.dart';
import 'package:flauncher/widgets/movie_playback_actions.dart';
import 'maintenance_p6_ui_test.dart' as baseline;

class EntryController extends baseline.PreferencePlayback {
  int opens=0, idleOpens=0;
  EntryController(super.preferences,super.watch);
  @override MovieSession openMovie(ContentItem movie) {opens++;return super.openMovie(movie);}
  @override MovieSession openMovieIdle(ContentItem movie) {idleOpens++;throw StateError('9016 never opens an idle movie');}
}
void main(){
 test('movie entry retains direct playback and enhanced incremental manual discovery',(){
  final source=File('lib/widgets/movie_playback_actions.dart').readAsStringSync();
  expect(source,contains('_service.movieManualResourceSearch.collect'));
  expect(source,contains('onDiscovered:'));
  expect(source,contains('exhaustive: true'));
  expect(source,contains('_session.setPlaying(true)'));
  expect(source,contains('default-movie-filename'));
  expect(source,contains('_service.play('));
 });
 testWidgets('9016 movie detail opens discovery immediately and plays the verified candidate without smart preparation',(tester)async{
  tester.view.physicalSize=const Size(1920,1080);tester.view.devicePixelRatio=1;
  addTearDown(tester.view.resetPhysicalSize);addTearDown(tester.view.resetDevicePixelRatio);
  await tester.runAsync(ContextQualifier.load);
  SharedPreferences.setMockInitialValues({});final prefs=await SharedPreferences.getInstance();
  final watch=MovieWatchStateStore(prefs),people=Personalization(prefs),owner=EntryController(prefs,MovieWatchStateStore(prefs));
  await tester.pumpWidget(MultiProvider(providers:[ChangeNotifierProvider.value(value:people),ChangeNotifierProvider.value(value:watch),ChangeNotifierProvider<PlaybackController>.value(value:owner)],child:const MaterialApp(home:Scaffold(body:MoviePlaybackActions(movie:baseline.movie,detailPresentation:true)))));
  await tester.pump();await tester.pump(const Duration(milliseconds:100));
  expect(owner.opens,1);expect(owner.idleOpens,0);expect(owner.smartPreparations,isEmpty);
  expect(find.text('准备观看'),findsNothing);expect(find.text('立即播放'),findsOneWidget);
  expect(find.text('更多资源'),findsOneWidget);expect(find.text('片库查找'),findsNothing);
  await tester.tap(find.text('立即播放'));await tester.pump();await tester.pump(const Duration(milliseconds:10));
  expect(owner.played,'B');expect(owner.smartPreparations,isEmpty);
  expect(owner.watch.getForMovie(people.activeId,baseline.movie)?.positionMs,399000);
  await tester.pumpWidget(const SizedBox());owner.dispose();people.dispose();watch.dispose();owner.watch.dispose();
 });
 test('movie entry contains no smart preparation or global quality-ranking dependency',(){
  final source=File('lib/widgets/movie_playback_actions.dart').readAsStringSync();
  expect(source,contains('_service.openMovie(widget.movie)'));
  for(final forbidden in ['SmartPreparationService','openMovieIdle','_smartPrimary','PreparationProgressView','compareIn'])expect(source, isNot(contains(forbidden)),reason:forbidden);
 });
}