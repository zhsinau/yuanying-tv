// Formal regression for the 8219 directory-focus and long-press failures.
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:flauncher/playback/movie_watch_state.dart';
import 'package:flauncher/playback/playback_controller.dart';
import 'maintenance_p6_ui_test.dart' as offline;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flauncher/models/content_item.dart';
import 'package:flauncher/playback/resource.dart';
import 'package:flauncher/widgets/web_search_page.dart';
import 'package:flauncher/widgets/launcher_search_keyboard.dart';
import 'package:flauncher/widgets/focus_keyboard_listener.dart';
import 'package:flauncher/widgets/tv_tile.dart';

const movie=ContentItem(id:'douban:777777',title:'八仙',isTv:false,overview:'',date:'2026',providerIds:{'douban':'777777'});
class RouteTrace extends NavigatorObserver {
 final events=<String>[];
 @override void didPush(Route<dynamic> route,Route<dynamic>? previousRoute){events.add('push:${route.runtimeType}');}
 @override void didPop(Route<dynamic> route,Route<dynamic>? previousRoute){events.add('pop:${route.runtimeType}');}
}
final results=<Map<String,Object?>>[];
void snapshot(String label,{List<String>? calls,int? short,int? long}) {
  results.add({'label':label,'focus':FocusManager.instance.primaryFocus?.debugLabel,
    if(calls!=null)'directoryCalls':List.of(calls),if(short!=null)'short':short,if(long!=null)'long':long});
}
Future<void> repeat(WidgetTester t) async {await t.sendKeyRepeatEvent(LogicalKeyboardKey.enter);}

class BrowserFixture {
 final key=GlobalKey<WebSearchPageState>();
 final routes=RouteTrace();
 offline.PreferencePlayback? service;
 MovieWatchStateStore? watch;
 final calls=<String>[];
 final gate=Completer<void>();
 Object? folderHandler;
 bool slow=false,deep=false;
 late final subdir=ShareFile(share:share,id:"nested",parentId:"folder",name:"子目录",path:"/八仙/子目录",size:0,directory:true);
 final first=ShareCandidate(shareId:'fixture-first',name:'first result',source:'fixture');
 final share=ShareCandidate(shareId:'fixture-site2',name:'site2 八仙',source:'fixture');
 late final directory=ShareFile(share:share,id:'folder',parentId:'0',name:'八仙',path:'/八仙',size:0,directory:true);
 late final archive=ShareFile(share:share,id:'archive',parentId:'folder',name:'解压.2026.1080p国语中字.7z',path:'/八仙/解压.2026.1080p国语中字.7z',size:1000000000);
 Future<Widget> wrap(Widget child)async {
  SharedPreferences.setMockInitialValues({'metadata.suggestion.enabled':false});
  final prefs=await SharedPreferences.getInstance();watch=MovieWatchStateStore(prefs);service=offline.PreferencePlayback(prefs,watch!);
  return MultiProvider(providers:[Provider<SharedPreferences>.value(value:prefs),ChangeNotifierProvider<PlaybackController>.value(value:service!)],child:MaterialApp(navigatorObservers:[routes],home:Scaffold(body:child)));
 }
 Future<void> mount(WidgetTester t)async {
  t.view.physicalSize=const Size(1920,1080);t.view.devicePixelRatio=1;
  addTearDown(t.view.resetPhysicalSize);addTearDown(t.view.resetDevicePixelRatio);
  await t.pumpWidget(await wrap(WebSearchPage(key:key,archiveTarget:movie,
   focusHeader:(){},focusDock:(){},showSettings:(){},search:(_,__)async=>[first,share],
   listDirectory:(s,parent,token)async {
    calls.add('${s.shareId}/$parent');
    if(slow)await gate.future;
    return parent=='0'?[directory]:(deep && parent=='folder'?[subdir]:[archive]);
   })));
  await t.pumpAndSettle();
  // Submit through the existing input route, replacing only user text entry.
  final future=key.currentState!.openInput();await t.pumpAndSettle();
  Navigator.of(t.element(find.byType(ResourceSearchInput))).pop('八仙');
  await t.pumpAndSettle();await future;
  expect(find.textContaining('site2 八仙'),findsOneWidget);
  key.currentState!.focusContent();await t.pump();
  await t.sendKeyEvent(LogicalKeyboardKey.arrowDown);await t.pump();
  snapshot('second search result selected',calls:calls);
  await t.sendKeyEvent(LogicalKeyboardKey.enter);await t.pumpAndSettle();
  snapshot('after opening site2 root',calls:calls);
 }
 Future<void> enterFolder(WidgetTester t,{bool refocus=true})async {
  if(refocus){key.currentState!.focusContent();await t.pump();}
  folderHandler=t.widget<TvTile>(find.byKey(ValueKey(directory.identity.id))).focusNode!.onKeyEvent;
  await t.sendKeyEvent(LogicalKeyboardKey.enter);await t.pumpAndSettle();
  final newTile=t.widget<TvTile>(find.byKey(ValueKey(archive.identity.id)));
  results.add({'label':'folder to archive handler identity','sameOldHandler':identical(folderHandler,newTile.focusNode!.onKeyEvent),'archiveHasLongCallback':newTile.onLongPress!=null});
  expect(find.textContaining(archive.name),findsOneWidget);
  snapshot('after opening nested folder',calls:calls);
 }
 Future<void> cleanup(WidgetTester t)async {
  if(!gate.isCompleted)gate.complete();await t.pumpAndSettle();
  await t.pumpWidget(const SizedBox());await t.pumpAndSettle();service?.dispose();watch?.dispose();
 }
}

void main(){
 tearDownAll(()async {
  await File('../8220_NAVIGATION_RESULTS.json').writeAsString(const JsonEncoder.withIndent('  ').convert(results));
 });
 testWidgets('full navigation then focused 7z long hold and repeats opens exactly one menu',(t)async {
  final f=BrowserFixture();await f.mount(t);await f.enterFolder(t);
  f.key.currentState!.focusContent();await t.pump();
  final tile=t.widget<TvTile>(find.ancestor(of:find.textContaining(f.archive.name),matching:find.byType(TvTile)));
  expect(tile.focusNode!.hasFocus,true);expect(tile.onLongPress,isNotNull);
  snapshot('actual archive focused',calls:f.calls);
  await t.sendKeyDownEvent(LogicalKeyboardKey.enter);
  await t.pump(const Duration(milliseconds:200));await repeat(t);
  await t.pump(const Duration(milliseconds:310));
  snapshot('full navigation at 510ms',calls:f.calls);
  expect(find.text('压缩包操作'),findsOneWidget);
  snapshot('menu after 510ms',calls:f.calls);
  for(var i=0;i<8;i++){await repeat(t);await t.pump(const Duration(milliseconds:100));}
  await t.sendKeyUpEvent(LogicalKeyboardKey.enter);await t.pumpAndSettle();
  snapshot('after repeats and release',calls:f.calls);
  expect(find.text('压缩包操作'),findsOneWidget);expect(find.text('正在查找…'),findsNothing);
  expect(f.calls,hasLength(2));
  await t.tap(find.text('返回'));await f.cleanup(t);
 });
 testWidgets('full navigation observes focus without manual refocus after folder replacement',(t)async {
  final f=BrowserFixture();await f.mount(t);await f.enterFolder(t,refocus:false);
  snapshot('archive screen naturally inherited focus',calls:f.calls);
  await t.sendKeyDownEvent(LogicalKeyboardKey.enter);await t.pump(const Duration(milliseconds:600));
  snapshot('natural focus held enter',calls:f.calls);
  await t.sendKeyUpEvent(LogicalKeyboardKey.enter);await t.pumpAndSettle();
  results.add({'label':'natural navigation menu outcome','menu':find.text('压缩包操作').evaluate().length,'calls':f.calls.toList()});
  expect(find.text('压缩包操作'),findsOneWidget);expect(f.calls,hasLength(2));
  await f.cleanup(t);
 });
 testWidgets('stale result index plus ENTER triggers directory loading text',(t)async {
  final f=BrowserFixture();await f.mount(t);await f.enterFolder(t);
  // Confirm how loading is displayed, without pretending this is a focused file.
  f.key.currentState!.handleBack();await t.pumpAndSettle();f.slow=true;
  f.key.currentState!.focusContent();await t.pump();
  await t.sendKeyDownEvent(LogicalKeyboardKey.enter);await t.pump();
  snapshot('directory short press invokes folder loading',calls:f.calls);
  expect(find.text('正在查找…'),findsOneWidget);
  await t.sendKeyUpEvent(LogicalKeyboardKey.enter);await f.cleanup(t);
 });
 testWidgets('listener only holds through repeat: measure callbacks before and after release',(t)async {
  var short=0,long=0;final node=FocusNode();
  await t.pumpWidget(MaterialApp(home:FocusKeyboardListener(
    onPressed:(_){short++;return KeyEventResult.handled;},onLongPress:(_){long++;return KeyEventResult.handled;},
    builder:(_)=>Focus(focusNode:node,autofocus:true,child:const Text('listener fixture')))));
  await t.pumpAndSettle();await t.sendKeyDownEvent(LogicalKeyboardKey.enter);
  await t.pump(const Duration(milliseconds:510));snapshot('listener first long',short:short,long:long);
  await repeat(t);await t.pump(const Duration(milliseconds:100));
  await t.sendKeyUpEvent(LogicalKeyboardKey.enter);await t.pump();
  snapshot('listener repeat then release',short:short,long:long);
  // One physical press remains one operation after repeat and release.
  expect(long,1);expect(short,0);
  await t.pumpWidget(const SizedBox());node.dispose();
 });
 testWidgets('listener prolonged repeats cannot retrigger long callback',(t)async {
  var short=0,long=0;final node=FocusNode();
  await t.pumpWidget(MaterialApp(home:FocusKeyboardListener(
    onPressed:(_){short++;return KeyEventResult.handled;},onLongPress:(_){long++;return KeyEventResult.handled;},
    builder:(_)=>Focus(focusNode:node,autofocus:true,child:const Text('listener fixture')))));
  await t.pumpAndSettle();await t.sendKeyDownEvent(LogicalKeyboardKey.enter);await t.pump(const Duration(milliseconds:510));
  await repeat(t);await t.pump(const Duration(milliseconds:510));
  snapshot('listener repeated long threshold',short:short,long:long);
  expect(long,1);await t.sendKeyUpEvent(LogicalKeyboardKey.enter);await t.pump();
  await t.pumpWidget(const SizedBox());node.dispose();
 });
 testWidgets('directory replacement clears stale handler without manual intervention',(t)async {
  final f=BrowserFixture();await f.mount(t);await f.enterFolder(t);
  f.key.currentState!.focusContent();await t.pump();
  final tile=t.widget<TvTile>(find.byKey(ValueKey(f.archive.identity.id)));
  expect(identical(f.folderHandler,tile.focusNode!.onKeyEvent),false);
  await t.sendKeyDownEvent(LogicalKeyboardKey.enter);await t.pump(const Duration(milliseconds:510));
  expect(find.text('压缩包操作'),findsOneWidget);
  await t.sendKeyUpEvent(LogicalKeyboardKey.enter);await t.pumpAndSettle();
  results.add({'label':'node callback control experiment','menuCount':find.text('压缩包操作').evaluate().length,'calls':List.of(f.calls)});
  expect(find.text('压缩包操作'),findsOneWidget);expect(f.calls,hasLength(2));
  await t.tap(find.text('返回'));await f.cleanup(t);
 });
 testWidgets('fresh archive only matches old PC test but includes sustained repeat events',(t)async {
  final f=BrowserFixture();
  await t.pumpWidget(await f.wrap(WebSearchPage(key:f.key,initialShare:f.share,archiveTarget:movie,
    focusHeader:(){},focusDock:(){},showSettings:(){},listDirectory:(_,__,___)async {f.calls.add('initial');return [f.archive];})));
  await t.pumpAndSettle();f.key.currentState!.focusContent();await t.pump();
  final tile=t.widget<TvTile>(find.byKey(ValueKey(f.archive.identity.id)));
  results.add({'label':'fresh archive node','handlerIsNull':tile.focusNode!.onKeyEvent==null});
  await t.sendKeyDownEvent(LogicalKeyboardKey.enter);await t.pump(const Duration(milliseconds:510));
  expect(find.text('压缩包操作'),findsOneWidget);await t.pumpAndSettle();
  for(var i=0;i<8;i++){await repeat(t);await t.pump(const Duration(milliseconds:100));}
  await t.sendKeyUpEvent(LogicalKeyboardKey.enter);await t.pumpAndSettle();
  results.add({'label':'fresh archive after repeats actual','menuCount':find.text('压缩包操作').evaluate().length,'consentCount':find.text('疑似资源 · 需云解压').evaluate().length,'routes':f.routes.events.toList(),'calls':f.calls.toList()});
  expect(find.text('压缩包操作'),findsOneWidget);expect(f.calls,hasLength(1));
  results.add({'label':'fresh archive repeats and release','menuCount':1,'calls':List.of(f.calls)});
  await t.tap(find.text('返回'));await f.cleanup(t);
 });

 testWidgets('fresh file short ENTER opens original consent and never directory loading',(t)async {
  final f=BrowserFixture();
  await t.pumpWidget(await f.wrap(WebSearchPage(key:f.key,initialShare:f.share,archiveTarget:movie,
    focusHeader:(){},focusDock:(){},showSettings:(){},listDirectory:(_,__,___)async {f.calls.add('initial');return [f.archive];})));
  await t.pumpAndSettle();f.key.currentState!.focusContent();await t.pump();
  await t.sendKeyDownEvent(LogicalKeyboardKey.enter);await t.pump(const Duration(milliseconds:100));
  await t.sendKeyUpEvent(LogicalKeyboardKey.enter);await t.pumpAndSettle();
  expect(find.text('疑似资源 · 需云解压'),findsOneWidget);expect(find.text('压缩包操作'),findsNothing);
  expect(find.text('正在查找…'),findsNothing);expect(f.calls,hasLength(1));
  results.add({'label':'fresh short press control','consent':true,'directoryCalls':f.calls.toList()});
  await t.tap(find.text('返回'));await f.cleanup(t);
 });
 testWidgets('listener controls: short with early repeats and long without repeats',(t)async {
  for(final hold in [100,450,510]) {
   var short=0,long=0;final node=FocusNode();
   await t.pumpWidget(MaterialApp(home:FocusKeyboardListener(
    onPressed:(_){short++;return KeyEventResult.handled;},onLongPress:(_){long++;return KeyEventResult.handled;},
    builder:(_)=>Focus(focusNode:node,autofocus:true,child:const Text('controls')))));
   await t.pumpAndSettle();await t.sendKeyDownEvent(LogicalKeyboardKey.enter);
   if(hold==450){await t.pump(const Duration(milliseconds:200));await repeat(t);await t.pump(const Duration(milliseconds:250));}
   else {await t.pump(Duration(milliseconds:hold));}
   await t.sendKeyUpEvent(LogicalKeyboardKey.enter);await t.pump();
   results.add({'label':'listener control','holdMs':hold,'short':short,'long':long});
   expect(short,hold<500?1:0);expect(long,hold>=500?1:0);
   await t.pumpWidget(const SizedBox());node.dispose();
  }
 });

 testWidgets('movie result through two folder levels, remote confirm, repeats, cancel and BACK',(t)async {
  final f=BrowserFixture()..deep=true;await f.mount(t);
  await t.sendKeyEvent(LogicalKeyboardKey.enter);await t.pumpAndSettle();
  expect(find.text('子目录'),findsOneWidget);
  await t.sendKeyEvent(LogicalKeyboardKey.enter);await t.pumpAndSettle();
  expect(find.textContaining(f.archive.name),findsOneWidget);expect(f.calls,hasLength(3));
  await t.sendKeyDownEvent(LogicalKeyboardKey.enter);await t.pump(const Duration(milliseconds:510));await t.pumpAndSettle();
  for(var n=0;n<10;n++){await repeat(t);await t.pump(const Duration(milliseconds:80));}
  await t.sendKeyUpEvent(LogicalKeyboardKey.enter);await t.pumpAndSettle();
  expect(find.text('压缩包操作'),findsOneWidget);
  await t.sendKeyEvent(LogicalKeyboardKey.arrowRight);await t.pump();
  await t.sendKeyDownEvent(LogicalKeyboardKey.enter);await t.pumpAndSettle();
  expect(find.text('疑似资源 · 需云解压'),findsOneWidget);
  for(var n=0;n<6;n++){await repeat(t);await t.pump(const Duration(milliseconds:100));}
  await t.sendKeyUpEvent(LogicalKeyboardKey.enter);await t.pumpAndSettle();
  expect(find.text('疑似资源 · 需云解压'),findsOneWidget);
  expect(f.service!.fake.listings,0);expect(f.service!.played,isNull);
  await t.binding.handlePopRoute();await t.pumpAndSettle();
  expect(find.text('疑似资源 · 需云解压'),findsNothing);expect(find.textContaining(f.archive.name),findsOneWidget);
  // Reopen and dismiss the menu through BACK without starting archive work.
  await t.sendKeyDownEvent(LogicalKeyboardKey.enter);await t.pump(const Duration(milliseconds:510));await t.pumpAndSettle();
  expect(find.text('压缩包操作'),findsOneWidget);
  await t.binding.handlePopRoute();await t.pumpAndSettle();
  await t.sendKeyUpEvent(LogicalKeyboardKey.enter);await t.pumpAndSettle();
  expect(find.text('压缩包操作'),findsNothing);expect(f.calls,hasLength(3));expect(f.service!.fake.listings,0);
  expect(f.key.currentState!.handleBack(),true);await t.pumpAndSettle();expect(find.text('子目录'),findsOneWidget);
  expect(f.key.currentState!.handleBack(),true);await t.pumpAndSettle();expect(find.text('八仙'),findsWidgets);
  await f.cleanup(t);
 });
 testWidgets('rapid focus change cancels old hold and orphan repeat or UP cannot activate new tile',(t)async {
  final a=FocusNode(),b=FocusNode();var shortA=0,longA=0,shortB=0,longB=0;
  await t.pumpWidget(MaterialApp(home:Scaffold(body:Row(children:[
   TvTile(focusNode:a,onPressed:()=>shortA++,onLongPress:()=>longA++,child:const Text('A')),
   TvTile(focusNode:b,onPressed:()=>shortB++,onLongPress:()=>longB++,child:const Text('B'))]))));
  a.requestFocus();await t.pump();await t.sendKeyDownEvent(LogicalKeyboardKey.enter);await t.pump(const Duration(milliseconds:200));
  b.requestFocus();await t.pump();await repeat(t);await t.pump(const Duration(milliseconds:800));
  await t.sendKeyUpEvent(LogicalKeyboardKey.enter);await t.pump();
  expect([shortA,longA,shortB,longB],[0,0,0,0]);
  await t.sendKeyDownEvent(LogicalKeyboardKey.enter);await t.pump(const Duration(milliseconds:510));
  for(var n=0;n<10;n++){await repeat(t);await t.pump(const Duration(milliseconds:80));}
  await t.sendKeyUpEvent(LogicalKeyboardKey.enter);await t.pump();expect([shortA,longA,shortB,longB],[0,0,0,1]);
  await t.sendKeyEvent(LogicalKeyboardKey.enter);await t.pump();expect(shortB,1);
  await t.pumpWidget(const SizedBox());a.dispose();b.dispose();
 });
 testWidgets('select long press, direction repeats and menu key retain one-operation behavior',(t)async {
  final node=FocusNode();var short=0,long=0,directions=0;
  await t.pumpWidget(MaterialApp(home:FocusKeyboardListener(onPressed:(k){if(k==LogicalKeyboardKey.arrowDown){directions++;}else{short++;}return KeyEventResult.handled;},onLongPress:(_){long++;return KeyEventResult.handled;},builder:(_)=>Focus(focusNode:node,autofocus:true,child:const Text('keys')))));
  await t.pumpAndSettle();await t.sendKeyDownEvent(LogicalKeyboardKey.select);await t.pump(const Duration(milliseconds:510));
  await t.sendKeyRepeatEvent(LogicalKeyboardKey.select);await t.pump(const Duration(seconds:1));await t.sendKeyUpEvent(LogicalKeyboardKey.select);
  expect(long,1);expect(short,0);
  await t.sendKeyDownEvent(LogicalKeyboardKey.arrowDown);await t.sendKeyRepeatEvent(LogicalKeyboardKey.arrowDown);await t.sendKeyUpEvent(LogicalKeyboardKey.arrowDown);expect(directions,2);
  await t.sendKeyDownEvent(LogicalKeyboardKey.contextMenu);await t.sendKeyRepeatEvent(LogicalKeyboardKey.contextMenu);await t.sendKeyUpEvent(LogicalKeyboardKey.contextMenu);expect(long,2);expect(short,0);
  await t.pumpWidget(const SizedBox());node.dispose();
 });

}
