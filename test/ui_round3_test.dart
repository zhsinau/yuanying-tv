import 'dart:io';
import 'package:transparent_image/transparent_image.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:flauncher/models/content_item.dart';
import 'package:flauncher/providers/discovery_service.dart';
import 'package:flauncher/providers/metadata_search.dart';
import 'package:flauncher/widgets/ui_style.dart';
import 'package:flauncher/widgets/content_layout.dart';
import 'package:flauncher/widgets/tv_tile.dart';
import 'package:flauncher/widgets/launcher_search_keyboard.dart';
import 'package:flauncher/widgets/metadata_search_page.dart';
import 'package:flauncher/widgets/detail_atmosphere.dart';
import 'package:flauncher/widgets/detail_information.dart';
import 'package:flauncher/widgets/detail_panel.dart';
import 'package:flauncher/widgets/settings_appearance.dart';
import 'ui_stage4_test.dart' show ManySuggestions;

class LoadedDiscovery extends DiscoveryService {
  List<ContentItem> loaded = [];
  @override List<ContentItem> get availableCandidates => loaded;
  void update(List<ContentItem> items) { loaded=items; notifyListeners(); }
}
ContentItem film(String id, {bool tv=false, Uri? backdrop}) => ContentItem(
  id:'tmdb:$id',isTv:tv,title:'测试作品',overview:'剧情简介，较长正文供滚动阅读。'*40,date:'2026',
  originalTitle:'Original title',genres:['剧情','悬疑'],countries:['中国'],
  directors:['导演甲'],cast:['演员甲','演员乙','演员丙'],backdrop:backdrop);

void main() {
  testWidgets('actual Material menu reference is 14; explicit unified tokens', (t) async {
    await t.pumpWidget(MaterialApp(theme:ThemeData(useMaterial3:true,brightness:Brightness.dark),home:Scaffold(
      body:SecondaryNavigation(onUp:(){},onDown:(){},child:TvTile(onPressed:(){},child:const Text('reference'))))));
    expect(DefaultTextStyle.of(t.element(find.text('reference'))).style.fontSize,14);
    expect(UiStyle.navigation.fontSize,17);
    expect(UiStyle.category.fontSize,14);
    expect(UiStyle.posterTitle.fontSize,UiStyle.category.fontSize);
    expect(UiStyle.gridTitle,UiStyle.posterTitle);
    expect(UiStyle.title.fontSize,18*1.5);
    expect(UiStyle.body.fontSize,12);
    expect(UiStyle.action.fontSize,UiStyle.category.fontSize);
    expect(UiStyle.searchMain.fontSize,14);
  }, skip: true /* Superseded by style B (round 3): left rail, flat shelf, no home atmosphere */);
  testWidgets('both search inputs default to existing remote keyboard and right suggestions', (t) async {
    await t.binding.setSurfaceSize(const Size(960,540));
    addTearDown(()=>t.binding.setSurfaceSize(null));
    await t.pumpWidget(MaterialApp(home:ResourceSearchInput(fullPage:true,suggestions:ManySuggestions())));
    expect(find.byType(LauncherSearchKeyboard),findsOneWidget);
    expect(find.byType(TextField),findsNothing);
    await t.tap(find.byKey(const ValueKey('search-key-0')));
    await t.pump(const Duration(milliseconds:400));await t.pump();
    expect(t.getRect(find.text('Suggestion 0')).left,greaterThan(t.getRect(find.byType(LauncherSearchKeyboard)).right));
    final suggestion=t.widget<TvTile>(find.ancestor(of:find.text('Suggestion 0'),matching:find.byType(TvTile)).first);
    suggestion.focusNode!.requestFocus();await t.pump();
    await t.sendKeyEvent(LogicalKeyboardKey.arrowUp);await t.pump();
    expect(t.widget<TvTile>(find.ancestor(of:find.text('返回'),matching:find.byType(TvTile)).first).focusNode!.hasFocus,true);
    await t.pumpWidget(const SizedBox());
    SharedPreferences.setMockInitialValues({});
    final controller=MetadataSearchController(preferences:await SharedPreferences.getInstance(),provider:ManySuggestions(),
      local:(q,type)=>[],lookup:(q,type,page,cancel)async=>MetadataPage([film('movie:1')]));
    await t.pumpWidget(MaterialApp(home:MetadataSearchPage(controller:controller)));
    expect(find.byType(LauncherSearchKeyboard),findsOneWidget);
    await t.tap(find.byKey(const ValueKey('search-key-0')));await t.pump();
    await t.tap(find.byKey(const ValueKey('search-key-1')));
    await t.pump(const Duration(milliseconds:500));await t.pump();
    expect(t.getRect(find.text('Suggestion 0')).left,greaterThan(t.getRect(find.byType(LauncherSearchKeyboard)).right));
    await t.tap(find.text('Suggestion 0'));await t.pump(const Duration(milliseconds:500));await t.pump();
    expect(find.byType(LauncherSearchKeyboard),findsNothing);
    expect(find.text('测试作品'),findsOneWidget);
    expect(t.takeException(),isNull);
    await t.pumpWidget(const SizedBox());controller.dispose();
  });
  testWidgets('remote keyboard preserves literal text and Back closes it before leaving', (t) async {
    await t.binding.setSurfaceSize(const Size(960,540));addTearDown(()=>t.binding.setSurfaceSize(null));
    await t.pumpWidget(MaterialApp(home:ResourceSearchInput(fullPage:true,suggestionEnabled:false)));
    await t.tap(find.byKey(const ValueKey('search-key-0')));await t.pump();
    expect(find.text('a'),findsOneWidget);
    await t.tap(find.byKey(const ValueKey('search-key-37')));await t.pump();
    expect(find.text('输入片名 / 拼音 / 首字母'),findsOneWidget);
    final pop=t.widget<WillPopScope>(find.byType(WillPopScope));
    expect(await pop.onWillPop!(),false);await t.pump();
    expect(find.byType(LauncherSearchKeyboard),findsNothing);
    expect(await pop.onWillPop!(),true);
    expect(t.takeException(),isNull);
  });
  for(final serial in [false,true]) {
    testWidgets('larger detail typography stays bounded and synopsis scrolls, serial=$serial', (t) async {
      await t.binding.setSurfaceSize(const Size(960,540));addTearDown(()=>t.binding.setSurfaceSize(null));
      final scroll=ScrollController();
      await t.pumpWidget(MaterialApp(home:DetailPanel(serial:serial,poster:const ColoredBox(color:Colors.grey),
        secondary:const Text('已经看过'),actions:const SizedBox(height:80,child:Text('片库查找',style:UiStyle.action)),
        information:DetailInformation(media:film('movie:1',tv:serial),serial:serial,scroll:scroll))));
      expect(t.takeException(),isNull);
      expect(scroll.position.maxScrollExtent,greaterThan(0));
      await t.pumpWidget(const SizedBox());scroll.dispose();
    });
  }
  testWidgets('settings body, switch labels and nested dialog inherit reduced typography', (t) async {
    BuildContext? inner;
    await t.pumpWidget(MaterialApp(home:SettingsAppearance(child:Builder(builder:(context){inner=context;return Scaffold(body:Column(children:[
      Text('设置',style:Theme.of(context).textTheme.titleLarge),SwitchListTile(value:false,onChanged:(_){},title:const Text('开关标签')),
    ]));}))));
    expect(t.widget<Text>(find.text('设置')).style!.fontSize,18);
    expect(DefaultTextStyle.of(t.element(find.text('开关标签'))).style.fontSize,13);
    final shown=showDialog<void>(context:inner!,builder:(_)=>const AlertDialog(title:Text('弹窗'),content:Text('说明文字')));
    await t.pumpAndSettle();
    expect(DefaultTextStyle.of(t.element(find.text('说明文字'))).style.fontSize,13);
    Navigator.of(t.element(find.text('弹窗'))).pop();await shown;
  });
}
