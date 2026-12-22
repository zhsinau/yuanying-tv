import 'dart:async';
import 'package:flutter/material.dart';import 'package:flutter_test/flutter_test.dart';
import 'package:flauncher/widgets/variety_catalogue.dart';import 'dev10_service_lifecycle_test.dart' as base;
void main(){testWidgets('actual widget does not regroup unchanged catalogue on unrelated notifications; revision invalidates', (tester)async{
 final x=(await tester.runAsync(base.fixture))!;x.source.block=true;x.source.entered=Completer<void>();x.source.gate=Completer<void>();
 final original=debugPrint,events=<String>[];debugPrint=(String? message,{int? wrapWidth}){if(message?.contains('catalogueProjection')==true)events.add(message!);};
 try{
 await tester.pumpWidget(MaterialApp(home:Scaffold(body:AnimatedBuilder(animation:x.smart,builder:(context,_)=>VarietyCatalogue(owner:x.smart,play:(_)async{},details:(_)async{},moreResources:(){},library:(){})))));
 await tester.pump();await tester.pump();await tester.pumpAndSettle();final initial=events.length;expect(initial,greaterThan(0));
 for(var i=0;i<10;i++){x.smart.notifyListeners();await tester.pump();}expect(events.length,initial);
 x.smart.catalogueRevision++;x.smart.notifyListeners();await tester.pump();expect(events.length,initial+1);
 await tester.pumpWidget(const SizedBox());x.source.gate!.complete();await tester.pump();expect(x.api.saves,0);
 }finally{debugPrint=original;x.controller.dispose();}
});}
