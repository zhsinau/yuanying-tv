import 'dart:convert';
import 'dart:io';
import 'package:crypto/crypto.dart';

/// Temporary diagnostics only. No resolver, task writer, queue or network access.
class ArchiveTaskSnapshot {
  final Future<Directory> Function() directory;
  final Future<void> Function()? betweenObservations;
  static const maxSourceBytes = 128 * 1024;
  static const maxReportBytes = 32 * 1024;
  static const activeKey = 'archive-rescue:active';
  static final _keyPattern = RegExp(r'^archive-rescue:v1:[A-Za-z0-9_-]{1,128}:[A-Za-z0-9_-]{1,256}$');
  static String digest(String value) => sha256.convert(utf8.encode(value)).toString();
  ArchiveTaskSnapshot(this.directory, {this.betweenObservations});

  Future<_Source> _read(Directory root, String key) async {
    final names = ['${digest(key)}.json'];
    final legacy = base64Url.encode(utf8.encode(key)).replaceAll('=', '');
    if (legacy.length <= 200) names.add('$legacy.json');
    for (var i = 0; i < names.length; i++) {
      final file = File('${root.path}/resource-discovery-v2/${names[i]}');
      try {
        final type = await FileSystemEntity.type(file.path, followLinks: false);
        if (type != FileSystemEntityType.file && type != FileSystemEntityType.notFound) return _Source('UNREADABLE');
        late RandomAccessFile handle;
        try { handle = await file.open(mode: FileMode.read); }
        on FileSystemException catch (e) {
          if (type == FileSystemEntityType.notFound && [2,3].contains(e.osError?.errorCode)) continue;
          return _Source('UNREADABLE');
        }
        late List<int> bytes;
        try {
          if (await handle.length() > maxSourceBytes) return _Source('OVERSIZE');
          bytes = await handle.read(maxSourceBytes + 1);
        }
        finally { await handle.close(); }
        if (bytes.length > maxSourceBytes) return _Source('OVERSIZE');
        final signature = sha256.convert(bytes).toString();
        try {
          final map = jsonDecode(utf8.decode(bytes));
          if (map is! Map<String, dynamic>) return _Source('CORRUPT', signature: signature);
          return _Source('OK', data: map, signature: '$i:$signature');
        } catch (_) { return _Source('CORRUPT', signature: signature); }
      } on FileSystemException { return _Source('UNREADABLE'); }
      catch (_) { return _Source('UNREADABLE'); }
    }
    return _Source('MISSING');
  }

  static String _status(Map map, String key) => !map.containsKey(key) ? 'MISSING' :
      map[key] == null ? 'NULL' : map[key] == '' ? 'EMPTY' : 'VALUE';
  static Map<String, Object?> _task(Map map, String key) {
    final value = map[key];
    return {'status': value != null && value is! String ? 'INVALID_TYPE' : _status(map, key),
      'isString': value is String, 'nonEmptyString': value is String && value.isNotEmpty};
  }
  static Map<String, Object?> _bool(Map map, String key) => {
    'status': map[key] != null && map[key] is! bool ? 'INVALID_TYPE' : _status(map, key),
    if (map[key] is bool) 'value': map[key]};
  static const _states = {'SEND_INTENT','CANCELLED_BEFORE_SEND','REJECTED','UNKNOWN',
    'RECEIPT','TASK_RUNNING','TASK_COMPLETED'};
  static const _errors = {'ARCHIVE_BUSINESS_REJECTED','ARCHIVE_TASK_MISSING',
    'ARCHIVE_RESPONSE_CONFLICT','ARCHIVE_SUBMISSION_UNCERTAIN','ARCHIVE_PENDING_REVIEW',
    'AUTH_REQUIRED','CANCELLED','TIMEOUT','NETWORK_FAILED','HTTP_FAILED','RECEIPT_PARSE',
    'SocketException','TimeoutException','FormatException'};
  static Map<String, Object?> _enum(Map map, String key, Set<String> allowed) => {
    'status': map[key] != null && map[key] is! String ? 'INVALID_TYPE' :
      _status(map,key) == 'VALUE' && !allowed.contains(map[key]) ? 'UNRECOGNIZED_VALUE' : _status(map,key),
    if (allowed.contains(map[key])) 'value': map[key]};
  static Map<String, Object?> _time(Map map, String key) {
    final value = map[key];
    if (!map.containsKey(key)) return {'status':'NOT_RECORDED'};
    if (value == null || value == '') return {'status':_status(map,key)};
    if (value is! String || value.length > 40) return {'status':'INVALID_TYPE'};
    final parsed = DateTime.tryParse(value);
    if (parsed == null || parsed.year < 2000 || parsed.year > 2100) return {'status':'INVALID_VALUE'};
    return {'status':'VALUE','value':parsed.toUtc().toIso8601String()};
  }
  static Map<String, Object?> _journal(_Source source, String key, String work) => {
    'taskKeyDigest':digest(key), 'readStatus':source.status,
    if (source.status == 'OK') ...{
      'matchesRequestedWork':source.data['movieKey'] is String ? source.data['movieKey']==work : null,
      for (final stage in ['save','unarchive']) stage:{
        'submitted':_bool(source.data,'${stage}Submitted'),
        'task':_task(source.data,'${stage}Task'),
        'state':_enum(source.data,'${stage}State',_states),
        'error':_enum(source.data,'${stage}Error',_errors),
        'intentAt':_time(source.data,'${stage}IntentAt')}}};

  Future<Map<String, Object?>> capture({required String requestedKey,
      required String requestedWork, String appBuild='8221'}) async {
    final report = <String,Object?>{'schema':1,'appBuild':appBuild,
      'snapshotCapturedAt':DateTime.now().toUtc().toIso8601String(),
      'snapshotAtomic':false,'requestedTaskDigest':digest(requestedKey),
      'requestedWorkDigest':digest(requestedWork)};
    if (!_keyPattern.hasMatch(requestedKey)) return {...report,'readStatus':'INVALID_REQUEST_KEY'};
    late Directory root;
    try { root = await directory(); }
    catch (_) { return {...report,'readStatus':'ROOT_UNAVAILABLE'}; }
    final first = <String,_Source>{activeKey:await _read(root,activeKey)};
    final active = first[activeKey]!;
    final linked = active.data['key'];
    final validLinked = linked is String && _keyPattern.hasMatch(linked);
    first[requestedKey] = await _read(root,requestedKey);
    if (validLinked && linked != requestedKey) first[linked] = await _read(root,linked);
    await betweenObservations?.call();
    var consistent = true;
    // Re-read the same bounded key set; do not follow a newly changed active key.
    for (final key in first.keys.toList().reversed) {
      final second = await _read(root,key);
      if (second.status != first[key]!.status || second.signature != first[key]!.signature) consistent=false;
    }
    final activeJournal = validLinked ? first[linked] : null;
    final stage = active.data['stage'];
    final activeTask = active.data['taskId'];
    final stageTask = activeJournal?.data['${stage}Task'];
    final current = first[requestedKey]!;
    report.addAll({'readStatus':'CAPTURED','consistentAcrossReads':consistent,
      'consistency':consistent?'BOUNDED_READS_EQUAL':'CHANGED_DURING_READ',
      'logicalSourceCount':first.length,
      'active':{'readStatus':active.status,
        'keyStatus':validLinked?'VALUE':_status(active.data,'key')=='VALUE'?'INVALID_VALUE':_status(active.data,'key'),
        if(validLinked) 'taskKeyDigest':digest(linked),
        'sameAsRequested':validLinked ? linked==requestedKey : null,
        'stage':_enum(active.data,'stage',{'save','unarchive'}),
        'task':_task(active.data,'taskId'),
        'matchesStageJournalTask':activeTask is String && activeTask.isNotEmpty &&
          stageTask is String && stageTask.isNotEmpty ? activeTask==stageTask : null},
      'currentJournal':_journal(current,requestedKey,requestedWork),
      if(validLinked && linked != requestedKey) 'otherActiveJournal':_journal(first[linked]!,linked,requestedWork),
      'localConditions':{
        'otherActiveWithoutValidTaskId': consistent && active.status=='OK' && validLinked ?
          linked!=requestedKey && !(activeTask is String && activeTask.isNotEmpty) : null,
        for(final s in ['save','unarchive']) '${s}SubmittedWithoutStringTask':
          consistent && current.status=='OK' ? current.data['${s}Submitted']==true && current.data['${s}Task'] is! String : null,
        for(final s in ['save','unarchive']) '${s}SubmittedWithoutValidTaskId':
          consistent && current.status=='OK' ? current.data['${s}Submitted']==true &&
            !(current.data['${s}Task'] is String && (current.data['${s}Task'] as String).isNotEmpty) : null}});
    if (utf8.encode(jsonEncode(report)).length > maxReportBytes) return {'schema':1,'readStatus':'REPORT_OVERSIZE'};
    return report;
  }
}

class _Source {
  final String status, signature;
  final Map<String,dynamic> data;
  _Source(this.status,{this.data=const {},this.signature=''});
}
