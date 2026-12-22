import 'dart:async';
import 'dart:math';
import 'episode_binding.dart';
import 'resource.dart';
import 'pansou.dart';

/// Supplementary discovery only: no parser, ranking, transfer or playback changes.
class SerialDirectorySupplement {
  final Future<SerialDirectoryListing> Function(ShareCandidate,String,String,Cancellation,int) read;
  final int directories, pages, depth, perDirectory;
  final Duration softLimit, absoluteLimit;
  const SerialDirectorySupplement({required this.read,this.directories=8,this.pages=16,
    this.depth=2,this.perDirectory=4,this.softLimit=const Duration(seconds:20),
    this.absoluteLimit=const Duration(seconds:39)});

  Future<List<EpisodeSourceBinding>> collect(List<EpisodeSourceBinding> roots,
      Cancellation parent, Stopwatch searchClock) async {
    final output=[...roots], queues=<String,List<_Directory>>{};
    for(final b in roots) {
      queues.putIfAbsent(b.share.checkKey,()=>[]).addAll([
        for(final row in b.snapshot) if(row.available && row.file.directory)
          _Directory(b,row.file.id,row.file.path,1)]);
    }
    final operation=Cancellation(), closed=Completer<void>();
    void close(){operation.cancel();if(!closed.isCompleted)closed.complete();}
    parent.attach(close);
    final remaining=absoluteLimit-searchClock.elapsed;
    final timer=Timer(remaining.isNegative?Duration.zero:remaining,close);
    var softClosed=false;
    final softTimer=Timer(softLimit,()=>softClosed=true);
    final seen=<String>{};
    final shares=queues.keys.toList();
    var count=0, charged=0, round=0;
    try {
      while(!parent.cancelled && !operation.cancelled && count<directories && charged<pages && !softClosed && searchClock.elapsed<absoluteLimit) {
        _Directory? next;
        for(var i=0;i<shares.length;i++) {
          final queue=queues[shares[round++%shares.length]]!;
          while(queue.isNotEmpty) {
            final row=queue.removeAt(0);
            if(row.depth<=depth && seen.add('${row.root.share.checkKey}:${row.fid}')){next=row;break;}
          }
          if(next!=null)break;
        }
        if(next==null)break;
        final row=next, cap=min(perDirectory,pages-charged);
        count++;charged+=cap;
        try {
          // race also bounds a resolver that ignores cancellation; late results stay private.
          final listing=await Future.any<SerialDirectoryListing?>([
            read(row.root.share,row.fid,row.path,operation,cap),closed.future.then((_)=>null)]);
          if(listing==null || parent.cancelled || operation.cancelled)break;
          if(listing.complete)charged-=cap-min(cap,listing.files.length~/50+1);
          output.add(EpisodeSourceBinding(contentKey:row.root.contentKey,kind:row.root.kind,
            share:row.root.share,directoryFid:row.fid,directoryPath:row.path,
            complete:listing.complete,snapshot:[for(final f in listing.files)EpisodeSnapshotFile(f)]));
          final children=[for(final f in listing.files)if(f.directory)_Directory(row.root,f.id,f.path,row.depth+1)];
          final queue=queues[row.root.share.checkKey]!;
          if(listing.complete && listing.files.length==1 && children.length==1){queue.insertAll(0,children);}else{queue.addAll(children);}
        } catch(_) {if(operation.cancelled || parent.cancelled)break;}
      }
    } finally {timer.cancel();softTimer.cancel();parent.detach(close);close();}
    return output;
  }
}
class _Directory {
  final EpisodeSourceBinding root;final String fid,path;final int depth;
  const _Directory(this.root,this.fid,this.path,this.depth);
}
