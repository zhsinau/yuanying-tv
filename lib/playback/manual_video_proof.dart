import 'discovery_storage.dart';
import 'resource.dart';
import 'serial_playback.dart';

String manualVideoKey(ShareFile f) => 'serial.manual-video.v1:${f.identity.id}';

bool _eligible(ShareFile f) => !f.directory && f.id.isNotEmpty &&
    f.share.shareId.isNotEmpty && f.parentId.isNotEmpty &&
    f.name.isNotEmpty && f.size>0 &&
    !RegExp(r'\.(zip|rar|7z|srt|ass|ssa|vtt|jpg|jpeg|png|webp|nfo|txt)$',
        caseSensitive:false).hasMatch(f.name);

/// Legacy records have no embedded fid: only the exact private storage key
/// supplies their resource identity. A folder permission is never a proof.
bool manualVideoProofMatches(Map? d, ShareFile f,
    {String? loadedKey, String? accountScope}) {
  if(d==null || !_eligible(f) || d['size'] is! int ||
      d['size']!=f.size || d['name']!=f.name || d['parent']!=f.parentId ||
      !['MP4','MKV'].contains(d['container'])) return false;
  if(loadedKey!=null && loadedKey!=manualVideoKey(f)) return false;
  if(d.containsKey('schema')) {
    if(d['schema']!=2 || d['videoTrackVerified']!=true ||
        d['identity']!=f.identity.id || d['fid']!=f.id ||
        d['shareId']!=f.share.shareId || d['accountOwned']!=f.accountOwned ||
        !d.containsKey('modified')) return false;
    if(f.accountOwned && (accountScope==null || accountScope.isEmpty ||
        d['accountScope']!=accountScope)) return false;
  } else {
    // The old owned namespace has no account discriminator. Do not infer one.
    if(f.accountOwned || loadedKey!=manualVideoKey(f)) return false;
    if(d.keys.any((k)=>!['size','name','parent','modified','container'].contains(k)))
      return false;
  }
  final modified=d['modified'];
  if(modified==null) return true; // Legacy resolver omitted this optional field.
  if(modified is! String || DateTime.tryParse(modified)==null) return false;
  // Never erase a known timestamp conflict or trust a missing current timestamp.
  return modified==f.modified?.toIso8601String();
}

/// Reconcile only the proof view. The resolved media and playback paths stay
/// untouched. Both inputs must refer to the same freshly listed file.
ShareFile manualProofFile(ShareFile listed, ShareFile resolved) {
  if(!_eligible(listed) || !_eligible(resolved) ||
      listed.identity.id!=resolved.identity.id || listed.id!=resolved.id ||
      listed.share.shareId!=resolved.share.shareId ||
      listed.accountOwned!=resolved.accountOwned || listed.name!=resolved.name ||
      listed.parentId!=resolved.parentId || listed.size!=resolved.size ||
      listed.modified!=null && resolved.modified!=null &&
          listed.modified!=resolved.modified) {
    throw const SerialPlaybackFailure('RESOURCE_CHANGED','文件元数据已变化，请刷新目录后重试');
  }
  return ShareFile(share:resolved.share,id:resolved.id,parentId:resolved.parentId,
    name:resolved.name,size:resolved.size,directory:resolved.directory,
    modified:resolved.modified ?? listed.modified,path:resolved.path,
    duration:resolved.duration,accountOwned:resolved.accountOwned,
    provenance:resolved.provenance,ancestorFids:resolved.ancestorFids);
}

/// Called only after the existing real container/track probe and readiness
/// validation. Never called by directory listing, recommendation or rendering.
Future<void> writeManualVideoProof(ResourceDiscoveryStorage storage,
    ShareFile listed, ShareFile resolved, String container,
    {String? accountScope}) async {
  final file=manualProofFile(listed,resolved);
  if(!['MP4','MKV'].contains(container) || file.accountOwned &&
      (accountScope==null || accountScope.isEmpty)) {
    throw const SerialPlaybackFailure('PROOF_IDENTITY','视频证明身份不完整');
  }
  await storage.write(manualVideoKey(file),{
    'schema':2,'identity':file.identity.id,'fid':file.id,
    'shareId':file.share.shareId,'accountOwned':file.accountOwned,
    if(file.accountOwned) 'accountScope':accountScope,
    'size':file.size,'name':file.name,'parent':file.parentId,
    'modified':file.modified?.toIso8601String(),'container':container,
    'videoTrackVerified':true,
  });
}
