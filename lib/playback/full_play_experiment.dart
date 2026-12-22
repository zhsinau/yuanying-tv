import 'dart:async';
import 'dart:convert';
import 'dart:math';
import 'package:crypto/crypto.dart';
import 'full_play_range_benchmark.dart';
import 'local_range_proxy.dart';
import 'network_client.dart';
import 'pansou.dart';
import 'quark_resolver.dart';
import 'resource.dart';

class FullPlayVariant {
  final Uri? url;
  final int size;
  final Map<String,Object?> evidence;
  final bool full, direct;
  FullPlayVariant(this.url,this.size,this.evidence,this.full,this.direct);
  static List<FullPlayVariant> parse(Map<String,dynamic> response,{double expectedDuration=8529}) {
    final data=response['data'];
    final list=data is Map ? data['video_list'] : null;
    if(list is! List)return [];
    num? number(dynamic v)=>v is num && v.isFinite && v>=0?v:null;
    String? label(dynamic v)=>v is String && RegExp(r'^[A-Za-z0-9_.-]{1,40}$').hasMatch(v)?v:null;
    return list.whereType<Map>().take(16).map((row){
      final info=row['video_info'];
      if(info is! Map)return FullPlayVariant(null,0,{'urlPresent':false,'reason':'VIDEO_INFO_MISSING'},false,false);
      final url=info['url'] is String?Uri.tryParse(info['url']):null;
      final valid=url!=null && url.scheme=='https' && url.host.isNotEmpty && url.userInfo.isEmpty;
      final duration=number(info['duration'])?.toDouble()??0;
      final size=number(info['size'])?.toInt()??0;
      final format=label(info['format'])?.toLowerCase();
      final hls=label(info['hls_type']);
      final accessible=row['accessable'];
      final full=duration>120 && (duration-expectedDuration).abs()<=max(2,expectedDuration*.01);
      final segmented=(hls!=null && !['','0','none','normal','mp4'].contains(hls.toLowerCase())) ||
        ['hls','m3u8','dash','mpd'].contains(format) ||
        url?.path.toLowerCase().endsWith('.m3u8')==true || url?.path.toLowerCase().endsWith('.mpd')==true;
      final direct=valid && full && accessible!=false && !segmented;
      return FullPlayVariant(valid?url:null,size,{
        'resolution':label(row['resolution']), 'format':format, 'duration':duration,
        'bytes':size, 'hlsType':hls, 'urlPresent':valid,
        if(accessible is bool)'accessible':accessible,
        'fullDurationMatches':full,'singleFileCandidate':direct,
        'separateAudioUrl':info['audio_url'] is String && (info['audio_url'] as String).isNotEmpty,
        'transStatus':label(row['trans_status']),
      },full,direct);
    }).toList();
  }
}

class FullPlayExperiment {
  static const targetBytes=90416675890;
  final QuarkShareResolver resolver;
  final Cancellation cancel;
  final void Function(Map<String,Object?>) emit;
  FullPlayExperiment(this.resolver,this.cancel,this.emit);
  Future<void> run(ShareFile owned)async{
    if(!const bool.fromEnvironment('VIDEO_FULL_PLAY_EXPERIMENT'))return;
    emit({'event':'begin','sourceBytes':owned.size,'sourceDuration':owned.duration,
      'identityScope':owned.accountOwned?'PERSONAL_LIST':'SHARE_REJECTED',
      'identityDigest':sha256.convert(utf8.encode(owned.identity.id)).toString(),
      'workers':24,'chunkBytes':PlaybackSession.chunkSize,'cacheBytes':512*1024*1024});
    try{
      if(!owned.accountOwned || owned.size!=targetBytes)throw const PlaybackFailure('OWNED_TARGET_REQUIRED');
      Map<String,dynamic>? response;
      for(var attempt=1;attempt<=2;attempt++){
        emit({'event':'apiAttempt','attempt':attempt,'method':'POST','host':'drive-pc.quark.cn',
          'path':'/1/clouddrive/file/v2/play','parameterProfile':'OFFICIAL_PC_RESOLUTIONS_FMP4'});
        try{response=await resolver.experimentalFullPlay(owned,cancel);break;}
        on PlaybackFailure catch(e){
          emit({'event':'apiAttemptFailure','attempt':attempt,'kind':e.kind});
          if(attempt==2 || e.kind!='NETWORK_FAILED')rethrow;
          await Future<void>.delayed(const Duration(seconds:1));cancel.check();
        }
      }
      if(response==null)throw const PlaybackFailure('RESOLVE_FAILED');
      // One documented normal default only if the server explicitly identifies
      // a parameter error, never on authorization denial or preview content.
      var code=response['code'];
      final parameterError=code!=0 &&
        RegExp(r'param|参数|resolution|supports',caseSensitive:false).hasMatch('${response['message']??''}');
      if(parameterError){
        emit({'event':'parameterCorrection','profile':'OFFICIAL_PC_DEFAULT_LOW','previousCode':code is num?code:null});
        response=await resolver.experimentalFullPlay(owned,cancel,defaultResolution:true);
        code=response['code'];
      }
      final variants=FullPlayVariant.parse(response);
      emit({'event':'apiResult','httpStatus':200,'businessCode':code is num?code:null,
        'businessStatus':response['status'] is num?response['status']:null,
        'variantCount':variants.length});
      for(var i=0;i<variants.length;i++){emit({'event':'variant','index':i,...variants[i].evidence});}
      if(code!=0){emit({'event':'stop','reason':'NORMAL_PLAY_API_REJECTED'});return;}
      final candidates=variants.where((v)=>v.direct).toList();
      candidates.sort((a,b){
        int rank(FullPlayVariant v)=>['raw','super','high','normal','low'].indexOf('${v.evidence['resolution']}');
        final ar=rank(a),br=rank(b);return (ar<0?99:ar).compareTo(br<0?99:br);
      });
      if(candidates.isEmpty){
        emit({'event':'stop','reason':variants.any((v)=>v.full)?'FULL_STREAM_NOT_DIRECT_OR_NOT_ACCESSIBLE':
          variants.any((v)=>(v.evidence['duration'] as num? ?? 0)>0 && (v.evidence['duration'] as num)<=120)?
          'NORMAL_PLAY_RETURNED_TRIAL':'FULL_URL_UNCONFIRMED'});return;
      }
      final selected=candidates.first;
      emit({'event':'selected',...selected.evidence});
      final a=await resolver.resolveShare(owned,cancel);
      final headers=await resolver.experimentalFullPlayHeaders(selected.url!);
      final data=response['data'];
      // Only the media cookie returned by THIS normal play response, never an
      // account-cookie read/export. Keep it ephemeral and never log its value.
      final serverCookie=data is Map?data['cookie']:null;
      if(serverCookie is String && serverCookie.isNotEmpty && !serverCookie.contains('\r') && !serverCookie.contains('\n')){
        headers['Cookie']=serverCookie;
      }
      emit({'event':'comparison','sameUrl':a.upstream==selected.url,
        'sameHost':a.upstream.host==selected.url!.host,'samePath':a.upstream.path==selected.url!.path,
        'aHost':a.upstream.host,'bHost':selected.url!.host,
        'aPathDigest':sha256.convert(utf8.encode(a.upstream.path)).toString(),
        'bPathDigest':sha256.convert(utf8.encode(selected.url!.path)).toString(),
        'aHeaderNames':a.headers.keys.toList()..sort(),'bHeaderNames':headers.keys.toList()..sort(),
        'serverMediaCookiePresent':serverCookie is String && serverCookie.isNotEmpty,
        'sameHeaderValues':a.headers.length==headers.length && a.headers.entries.every((e)=>headers[e.key]==e.value)});
      final aRange=await rangeProbe('A',a.upstream,a.headers,owned.size);
      final bRange=await rangeProbe('B',selected.url!,headers,selected.size);
      if(aRange==null || bRange==null){emit({'event':'stop','reason':'RANGE_INCOMPATIBLE'});return;}
      if(a.upstream==selected.url && a.headers.length==headers.length && a.headers.entries.every((e)=>headers[e.key]==e.value)){
        emit({'event':'stop','reason':'SAME_ADDRESS_AND_HEADERS'});return;
      }
      final bFile=ShareFile(share:owned.share,id:owned.id,parentId:owned.parentId,name:owned.name,
        size:bRange,duration:8529,accountOwned:true);
      final b=ResolvedMedia(file:bFile,upstream:selected.url!,headers:headers,
        refresh:(_)async=>throw const PlaybackFailure('EXPERIMENT_ADDRESS_EXPIRED'));
      emit({'event':'benchmarkStart','sameRepresentationBytes':a.file.size==b.file.size,
        'aBytes':a.file.size,'bBytes':b.file.size,'phaseSeconds':30,'maximumSinkBytes':128*1024*1024});
      final aResult=await FullPlayRangeBenchmark.run('A',a,cancel,emit);
      cancel.check();
      final bResult=await FullPlayRangeBenchmark.run('B',b,cancel,emit);
      final av=(aResult['verifiedMbps'] as num?)?.toDouble()??0;
      final bv=(bResult['verifiedMbps'] as num?)?.toDouble()??0;
      if(av>0 && bv>=av*1.5 && aResult['rangeFailure']==null && bResult['rangeFailure']==null){
        emit({'event':'repeatConfirmation','reason':'B_AT_LEAST_1_5_A','note':'SAME_PARAMETERS_FRESH_LOCAL_CACHE'});
        await FullPlayRangeBenchmark.run('A2',a,cancel,emit);cancel.check();
        await FullPlayRangeBenchmark.run('B2',b,cancel,emit);
      }
      emit({'event':'stop','reason':'AB_COMPLETE'});
    }catch(e){emit({'event':'stop','reason':cancel.cancelled?'USER_CANCELLED':e is PlaybackFailure?e.kind:'ERROR',
      'errorType':e.runtimeType.toString()});}
  }

  Future<int?> rangeProbe(String label,Uri url,Map<String,String> headers,int metadataSize)async{
    final client=playbackHttpClient()..connectionTimeout=const Duration(seconds:12)..autoUncompress=false;
    void abort()=>client.close(force:true);
    cancel.attach(abort);final timer=Timer(const Duration(seconds:18),abort);
    try{
      final request=await client.getUrl(url);headers.forEach(request.headers.set);
      request.headers.set('Accept-Encoding','identity');request.headers.set('Range','bytes=0-0');
      final response=await request.close();
      final match=RegExp(r'^bytes 0-0/(\d+)$').firstMatch(response.headers.value('content-range')??'');
      final total=match==null?0:int.tryParse(match[1]!)??0;
      var bytes=0;await for(final part in response){bytes+=part.length;if(bytes>1024)break;}
      final mime=response.headers.contentType?.mimeType??'';
      final manifest=mime.contains('mpegurl') || mime.contains('dash+xml');
      final valid=response.statusCode==206 && !manifest && response.contentLength==1 && bytes==1 && total>0 &&
        (metadataSize<=0 || total==metadataSize);
      emit({'event':'rangeProbe','label':label,'httpStatus':response.statusCode,'valid':valid,
        'receivedBytes':bytes,'totalBytes':total,'metadataBytes':metadataSize,
        'mime':response.headers.contentType?.mimeType});
      return valid?total:null;
    }catch(e){emit({'event':'rangeProbe','label':label,'valid':false,'errorType':e.runtimeType.toString()});return null;}
    finally{timer.cancel();cancel.detach(abort);abort();}
  }
}
