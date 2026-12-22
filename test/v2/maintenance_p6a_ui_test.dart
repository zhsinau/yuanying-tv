import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flauncher/models/content_item.dart';
import 'package:flauncher/widgets/content_grid.dart';
const movie=ContentItem(id:'tmdb:1',isTv:false,title:'fixture',overview:'',date:'2026');
void main(){
 testWidgets('long remote enter removes menu without short opening; normal enter preserved',(tester)async {
  final key=GlobalKey<ContentGridState>();var opened=0,removed=0;
  await tester.pumpWidget(MaterialApp(home:Scaffold(body:SizedBox(height:360,child:ContentGrid(key:key,items:const [movie],onOpen:(_)async{opened++;},onLongPress:(_)async{removed++;})))));
  key.currentState!.focusContent();await tester.pump();
  await tester.sendKeyDownEvent(LogicalKeyboardKey.enter);await tester.pump(const Duration(seconds:1));await tester.sendKeyUpEvent(LogicalKeyboardKey.enter);await tester.pump();
  expect(removed,1);expect(opened,0);
  await tester.sendKeyEvent(LogicalKeyboardKey.enter);await tester.pump();expect(opened,1);
 });

}
