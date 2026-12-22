import 'dart:async';
import 'package:flutter_test/flutter_test.dart';
import 'package:flauncher/playback/playback_priority.dart';
import 'package:flauncher/playback/serial_transfer_batch.dart';
import 'package:flauncher/playback/resource.dart';

void main(){
 test('cancelling an admission waiter clears batch waiting state without cloud work',()async{
  final gate=PlaybackPriority.shared,release=PlaybackPriority.shared.begin(),batch=SerialTransferBatch();var calls=0;
  final f=ShareFile(share:const ShareCandidate(shareId:'fixture',name:'fixture'),id:'cancel',parentId:'0',name:'cancel.mkv',size:6000000000);
  try{
    final work=gate.inBackground(()=>batch.start([f],(_,__)async{calls++;}));
    await Future<void>.delayed(Duration.zero);expect(batch.waiting,true);
    batch.token.cancel();await work;
    expect(calls,0);expect(batch.waiting,false);expect(batch.running,false);
  }finally{release();batch.dispose();}
 });
 test('a queued background reservation yields to playback without repeating an attempt or holding the cloud lane',()async{
  final gate=PlaybackPriority.shared,first=SerialTransferBatch(),second=SerialTransferBatch(),user=SerialTransferBatch();
  ShareFile file(String id)=>ShareFile(share:const ShareCandidate(shareId:'fixture',name:'fixture'),id:id,parentId:'0',name:'$id.mkv',size:6000000000);
  final hold=Completer<void>(),started=Completer<void>();final order=<String>[];
  final a=gate.inBackground(()=>first.start([file('a')],(f,_)async{order.add(f.id);started.complete();await hold.future;}));
  await started.future;
  final b=gate.inBackground(()=>second.start([file('b')],(f,_)async{order.add(f.id);}));
  await Future<void>.delayed(Duration.zero);
  final release=gate.begin();
  try{
   final foreground=gate.essential(()=>user.start([file('user')],(f,_)async{order.add(f.id);}));
   hold.complete();await foreground;
   expect(order,['a','user']);expect(second.running,true);
   release();await Future.wait([a,b]);
   expect(order,['a','user','b']);expect(second.attempts[file('b').identity.id],1);
  }finally{release();first.dispose();second.dispose();user.dispose();}
 });
}
