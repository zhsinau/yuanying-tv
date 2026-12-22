import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'package:crypto/crypto.dart';
import 'discovery_storage.dart';
import 'serial_archive_attempts.dart';

class ArchiveUnblockFailure implements Exception {
  final String code;
  const ArchiveUnblockFailure(this.code);
}
class ArchiveUnblockPreview {
  final String accountId, requestedKey;
  final Map<String, _Evidence> sources;
  ArchiveUnblockPreview._(this.accountId, this.requestedKey, this.sources);
  String get summary => '旧任务阶段：${sources.values.first.data['stage']}；云端结果未知。';
}
class _Evidence {
  final String filename;
  final List<int> bytes;
  final Map<String,dynamic> data;
  _Evidence(this.filename,this.bytes,this.data);
  String get hash => sha256.convert(bytes).toString();
}

/// User-only, local emergency release. No resolver, cloud API or retry capability.
class ArchiveManualUnblock {
  final Future<Directory> Function() directory;
  final Future<String?> Function() account;
  final bool Function() eligible;
  /// Fault injection only. Production leaves this null.
  final Future<void> Function(String)? checkpoint;
  static const activeKey='archive-rescue:active';
  static const maxBytes=1024*1024;
  static final _key=RegExp(r'^archive-rescue:v1:[A-Za-z0-9_-]{1,128}:[A-Za-z0-9_-]{1,256}$');
  static final _id=RegExp(r'^[A-Za-z0-9_-]{1,256}$');
  ArchiveManualUnblock({required this.directory,required this.account,required this.eligible,this.checkpoint});
  static Never _fail(String code)=>throw ArchiveUnblockFailure(code);
  static String _hash(String s)=>sha256.convert(utf8.encode(s)).toString();
  static bool _secret(Object? value) {
    if(value is Map)return value.entries.any((e)=>RegExp(r'cookie|token|url|authorization|password',caseSensitive:false).hasMatch('${e.key}') || _secret(e.value));
    if(value is List)return value.any(_secret);
    return value is String && RegExp(r'https?://|Bearer\s',caseSensitive:false).hasMatch(value);
  }
  Future<_Evidence> _read(Directory root,String key)async {
    final legacy=base64Url.encode(utf8.encode(key)).replaceAll('=','');
    final names=['${_hash(key)}.json',if(legacy.length<=200)'$legacy.json'];
    for(final name in names) {
      final f=File('${root.path}/resource-discovery-v2/$name');
      final type=await FileSystemEntity.type(f.path,followLinks:false);
      if(type!=FileSystemEntityType.file && type!=FileSystemEntityType.notFound)_fail('SOURCE_UNREADABLE');
      RandomAccessFile handle;
      try {handle=await f.open(mode:FileMode.read);}
      on FileSystemException catch(e){if(type==FileSystemEntityType.notFound && [2,3].contains(e.osError?.errorCode))continue;_fail('SOURCE_UNREADABLE');}
      late List<int> bytes;
      try {if(await handle.length()>maxBytes)_fail('SOURCE_OVERSIZE');bytes=await handle.read(maxBytes+1);}
      finally {await handle.close();}
      if(bytes.length>maxBytes)_fail('SOURCE_OVERSIZE');
      Object? data;
      try {data=jsonDecode(utf8.decode(bytes));}catch(_){_fail('SOURCE_CORRUPT');}
      if(data is! Map<String,dynamic> || _secret(data))_fail('SOURCE_INVALID');
      return _Evidence(name,bytes,data);
    }
    _fail('SOURCE_MISSING');
  }
  Future<ArchiveUnblockPreview> _inspect(String requestedKey)async {
    if(!eligible())_fail('MOVIE_SESSION_PRESENT');
    if(!_key.hasMatch(requestedKey))_fail('IDENTITY_INVALID');
    final owner=await account();
    if(owner==null || !RegExp(r'^[a-f0-9]{64}$').hasMatch(owner))_fail('ACCOUNT_UNAVAILABLE');
    final root=await directory();
    final a=await _read(root,activeKey),oldKey=a.data['key'],stage=a.data['stage'];
    if(oldKey is! String || !_key.hasMatch(oldKey) || oldKey==requestedKey || !['save','unarchive'].contains(stage))_fail('ACTIVE_INELIGIBLE');
    final task=a.data['taskId'];
    if(task!=null && task!='')_fail('ACTIVE_HAS_RECEIPT');
    final j=await _read(root,oldKey),data=j.data;
    if(data['${stage}Submitted']!=true || (data['${stage}Task']!=null && data['${stage}Task']!=''))_fail('JOURNAL_INELIGIBLE');
    if(data['attemptId']!=null)_fail('ATTEMPT_NOT_SUPPORTED');
    if(data['account']!=null && data['account']!=owner)_fail('ACCOUNT_CONFLICT');
    final scope=data['scopeFid'],work=data['movieKey'];
    if(scope is! String || !_id.hasMatch(scope) || work is! String || work.isEmpty)_fail('IDENTITY_INCOMPLETE');
    final registryKey='quark-workspace:v243:$owner',r=await _read(root,registryKey),rootFid=r.data['rootFid'];
    final jobs=r.data['jobs'];
    final job=jobs is Map ? jobs[scope]:null;
    if(rootFid is! String || !_id.hasMatch(rootFid) || rootFid==scope || job is! Map ||
      job['fid']!=scope || job['rootFid']!=rootFid || job['createdByLauncher']!=true ||
      job['journalKey']!=oldKey || job['movieKey']!=work ||
      !['PENDING_SERVER_TASK','ACTIVE','QUARANTINED_UNKNOWN'].contains(job['state']) || job['deleteTaskId']!=null)_fail('OWNERSHIP_CONFLICT');
    if(jobs.values.whereType<Map>().where((x)=>x['journalKey']==oldKey).length!=1)_fail('OWNERSHIP_CONFLICT');
    if(await account()!=owner || !eligible())_fail('CONTEXT_CHANGED');
    return ArchiveUnblockPreview._(owner,requestedKey,{activeKey:a,oldKey:j,registryKey:r});
  }
  Future<T> _locked<T>(Future<T> Function() action) => SerialArchiveAttempts.withLocalMaintenance(action);
  Future<ArchiveUnblockPreview> preview(String requestedKey)=>_locked(()=>_inspect(requestedKey));
  static bool _same(ArchiveUnblockPreview a,ArchiveUnblockPreview b)=>a.accountId==b.accountId &&
    a.sources.length==b.sources.length && a.sources.entries.every((e)=>b.sources[e.key]?.hash==e.value.hash && b.sources[e.key]?.filename==e.value.filename);
  Future<String> release(ArchiveUnblockPreview confirmed) => _locked(()async {
    final fresh=await _inspect(confirmed.requestedKey);
    if(!_same(confirmed,fresh))_fail('SOURCE_CHANGED');
    await checkpoint?.call('beforeBackup');
    final root=await directory();
    final folder=Directory('${root.path}/archive-manual-unblock-backups-v1');
    final type=await FileSystemEntity.type(folder.path,followLinks:false);
    if(type!=FileSystemEntityType.notFound && type!=FileSystemEntityType.directory)_fail('BACKUP_UNSAFE');
    await folder.create(recursive:true);
    final file=File('${folder.path}/${DateTime.now().toUtc().microsecondsSinceEpoch}-${Random.secure().nextInt(1<<30)}.json');
    if(await file.exists())_fail('BACKUP_CONFLICT');
    final backup=jsonEncode({'schema':1,'decision':'MANUAL_LOCAL_RELEASE_CLOUD_UNKNOWN',
      'confirmedAt':DateTime.now().toUtc().toIso8601String(),'account':fresh.accountId,
      'sources':{for(final e in fresh.sources.entries)e.key:{'filename':e.value.filename,'sha256':e.value.hash,'base64':base64Encode(e.value.bytes)}}});
    await file.writeAsString(backup,flush:true);
    await checkpoint?.call('backupWritten');
    if(await file.readAsString()!=backup)_fail('BACKUP_VERIFY_FAILED');
    await checkpoint?.call('beforeRelease');
    if(!_same(fresh,await _inspect(confirmed.requestedKey)))_fail('SOURCE_CHANGED');
    await checkpoint?.call('writeActive');
    if(!_same(fresh,await _inspect(confirmed.requestedKey)))_fail('SOURCE_CHANGED');
    // No await between the final eligibility check and initiating the local write.
    if(!eligible())_fail('CONTEXT_CHANGED');
    await ResourceDiscoveryStorage(directory:directory).write(activeKey,{});
    await checkpoint?.call('afterRelease');
    final active=await _read(root,activeKey);
    if(active.data.isNotEmpty)_fail('RELEASE_UNCONFIRMED');
    for(final e in fresh.sources.entries.where((e)=>e.key!=activeKey)) {
      final current=await _read(root,e.key);
      if(current.hash!=e.value.hash)_fail('POSTCHECK_CHANGED');
    }
    return '本地阻塞已解除；旧云任务结果仍未知。未提交新任务。';
  });
}
