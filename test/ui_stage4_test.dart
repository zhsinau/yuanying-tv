import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:flauncher/providers/metadata_search.dart';
import 'package:flauncher/widgets/metadata_search_page.dart';

class ManySuggestions extends SuggestionProvider {
  @override bool get unavailable=>false;
  @override Future<List<String>> suggest(String q,MetadataCancellation c) async=>List.generate(32,(i)=>'Suggestion $i');
}
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('remote suggestion parser retains first 20 in provider order',() {
    final names=IqiyiSuggestion.parse({'code':'A00000','data':List.generate(32,(i)=>{'name':'Suggestion $i'})});
    expect(names,hasLength(20));expect(names.first,'Suggestion 0');expect(names.last,'Suggestion 19');
  });
  testWidgets('suggestions beyond ten scroll with D-pad and preserve current focus',(tester)async {
    await tester.binding.setSurfaceSize(const Size(960,540));
    addTearDown(()=>tester.binding.setSurfaceSize(null));
    SharedPreferences.setMockInitialValues({});
    final controller=MetadataSearchController(preferences:await SharedPreferences.getInstance(),provider:ManySuggestions(),local:(q,t)=>[],lookup:(q,t,p,c)async=>const MetadataPage([]));
    await tester.pumpWidget(MaterialApp(theme:ThemeData.dark(),home:MetadataSearchPage(controller:controller)));
    controller.setQuery('query',immediate:true);
    await tester.pump(const Duration(milliseconds:500));await tester.pump();
    expect(controller.suggestions,hasLength(20));
    await tester.tap(find.text('Suggestion 0'));await tester.pump();
    // Selection starts a new query. Focus the first retained suggestion.
    await tester.pump(const Duration(milliseconds:500));await tester.pump();
    final scope=FocusManager.instance.primaryFocus!.nearestScope!;
    scope.descendants.firstWhere((n)=>n.debugLabel=='Suggestion Suggestion 0').requestFocus();
    await tester.pump();
    for(var i=0;i<12;i++) {await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);await tester.pumpAndSettle();}
    expect(FocusManager.instance.primaryFocus!.debugLabel,'Suggestion Suggestion 12');
    expect(tester.getRect(find.text('Suggestion 12')).bottom,lessThan(540));
    controller.refreshLocal();await tester.pump();
    expect(FocusManager.instance.primaryFocus!.debugLabel,'Suggestion Suggestion 12');
    expect(tester.takeException(),isNull);
    await tester.pumpWidget(const SizedBox());controller.dispose();
  });
}
