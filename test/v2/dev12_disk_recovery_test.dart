import 'dart:io';
import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';
import 'package:flauncher/playback/discovery_storage.dart';
import 'package:flauncher/playback/scope_unknown_recovery.dart';
import 'package:flauncher/playback/serial_archive_attempts.dart';
import 'package:flauncher/playback/context_qualification.dart';
import 'package:flauncher/playback/pansou.dart';
import 'scope_unknown_recovery_test.dart' as recovery;
import 'archive_attempts_test.dart' as archive;
import 'archive_batch_recovery_test.dart' show show;
import 'final_resolver_test.dart' as f;
import '../support/wait.dart';

void main(){
 TestWidgetsFlutterBinding.ensureInitialized();
 setUp(ContextQualifier.load);
 test('current UNKNOWN scope journals survive real disk reopen without mutation or cloud submit',()async{
  final dir=await Directory.systemTemp.createTemp('ltv-dev12-journal-');
  try{
   final fixture=await recovery.scene(),writer=ResourceDiscoveryStorage(directory:()async=>dir);
   for(final e in fixture.data.entries)await writer.write(e.key,e.value);
   final reader=ResourceDiscoveryStorage(directory:()async=>dir),api=recovery.RecoveryApi();
   final before=<String,String>{};
   await for(final file in dir.list(recursive:true)){if(file is File)before[file.path]=await file.readAsString();}
   await ScopeUnknownRecovery(api,reader).inspect(show,f.archive);
   expect(api.calls,isEmpty);
   for(final e in fixture.data.entries)expect(jsonEncode(await reader.readCritical(e.key)),jsonEncode(e.value));
   final after=<String,String>{};await for(final file in dir.list(recursive:true)){if(file is File)after[file.path]=await file.readAsString();}
   expect(after,before);
  }finally{await deleteWhenReleased(dir);}
 });
 test('completed current archive receipts reopen from real disk and never repeat save or unarchive',()async{
  final dir=await Directory.systemTemp.createTemp('ltv-dev12-complete-');
  try{
   final api=archive.AttemptsApi(),store=ResourceDiscoveryStorage(directory:()async=>dir);
   final first=await SerialArchiveAttempts(api,store).rescue(show,f.archive,Cancellation(),recoveryOnly:false);
   expect(first,isNotEmpty);expect(api.saves,1);expect(api.extracts,1);
   final second=await SerialArchiveAttempts(api,ResourceDiscoveryStorage(directory:()async=>dir)).rescue(show,f.archive,Cancellation(),recoveryOnly:false);
   expect(second.map((f)=>f.identity.id),first.map((f)=>f.identity.id));
   expect(api.saves,1);expect(api.extracts,1);expect(second.every((f)=>f.accountOwned),true);
  }finally{await deleteWhenReleased(dir);}
 });
}
