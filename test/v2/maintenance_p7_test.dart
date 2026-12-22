import 'package:flutter_test/flutter_test.dart';
import 'package:flauncher/playback/quark_workspace.dart';
void main(){test('owned IDLE scopes become eligible at exactly30 idle days only',(){
 final now=DateTime.utc(2026,10,15),row=<String,dynamic>{'createdByLauncher':true,'state':'IDLE','lastUsed':DateTime.utc(2026,9,15).toIso8601String()};
 expect(QuarkWorkspace.collectable(row,now),true);
 expect(QuarkWorkspace.collectable(row,now.subtract(const Duration(milliseconds:1))),false);
 expect(QuarkWorkspace.collectable({...row,'createdByLauncher':false},now),false);
 for(final state in ['ACTIVE','PLAYING','EXTRACTING','UNKNOWN'])expect(QuarkWorkspace.collectable({...row,'state':state},now),false);
 expect(QuarkWorkspace.collectable({...row,'lastUsed':'invalid'},now),false);
 expect(QuarkWorkspace.collectable({...row,'lastUsed':now.add(const Duration(days:1)).toIso8601String()},now),false);
});}
