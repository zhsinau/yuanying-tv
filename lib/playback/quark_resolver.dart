import 'dart:async';
import '../app_identity.dart';
import 'dart:convert';
import 'episode_binding.dart';
import 'package:crypto/crypto.dart';
import 'dart:io';
import 'package:flutter/services.dart';
import 'pansou.dart';
import 'resource.dart';
import 'local_range_proxy.dart';
import 'search_trace.dart';
import 'quark_relay.dart';

class WorkspaceDeletePending implements Exception {
  final String taskId;
  const WorkspaceDeletePending(this.taskId);
}

/// Credentials stay in Android's private account store, never in discovery
/// evidence, UI models, player intents or ordinary logs.
class QuarkShareResolver {
  static const platform = MethodChannel('ltv/playback');
  static const ua =
      'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) quark-cloud-drive/2.5.20 Chrome/100.0.4896.160 Electron/18.3.5.4-b478491100 Safari/537.36 Channel/pckk_other_ch';
  final JsonTransport transport;
  final QuarkRelay relay;
  QuarkShareResolver({this.transport = const JsonTransport(), QuarkRelay? relay})
      : relay = relay ?? QuarkRelay();
  final _cookies = <String, Cookie>{};
  bool _loaded = false;
  final _directoryAccess = <String,(String,DateTime)>{};
  final _inspectionContexts = <String, (String, Map, DateTime)>{};
  Future<void> _load() async {
    if (_loaded) return;
    final values =
        await platform.invokeListMethod<String>('readQuarkCookies') ?? [];
    for (final value in values) {
      try {
        final c = Cookie.fromSetCookieValue(value);
        _cookies[c.name] = c;
      } catch (_) {}
    }
    _loaded = true;
  }

  Future<Map<String, dynamic>> _request(Uri uri,
      {Map<String, dynamic>? body, Cancellation? cancellation,
      String? relayToken}) async {
    await _load();
    var changed = false;
    final result = await transport
        .request(uri, body: body, cancellation: cancellation, headers: {
      'User-Agent': ua,
      'Referer': 'https://pan.quark.cn/',
      'Origin': 'https://pan.quark.cn',
      // The account cookie never goes to the relay.
      if (relayToken != null) 'x-relay-token': relayToken,
      if (_cookies.isNotEmpty && relayToken == null)
        'Cookie': _cookies.values.map((c) => '${c.name}=${c.value}').join('; ')
    }, cookies: (values) {
      for (final value in values) {
        try {
          final c = Cookie.fromSetCookieValue(value);
          _cookies[c.name] = c;
          changed = true;
        } catch (_) {}
      }
    });
    if (changed)
      await platform.invokeMethod('writeQuarkCookies',
          _cookies.values.map((c) => c.toString()).toList());
    return result;
  }

  /// Playback waits for this one, and asking twice changes nothing: when no
  /// answer came for a while, a second connection is tried beside the first.
  static const secondRequestAfter = Duration(milliseconds: 3500);
  Future<Map<String, dynamic>> _firstAnswer(
      Future<Map<String, dynamic>> Function(Cancellation) ask,
      Cancellation? cancellation) async {
    final both = [Cancellation(), Cancellation()];
    void stop() { for (final t in both) t.cancel(); }
    cancellation?.check();
    cancellation?.attach(stop);
    final answer = Completer<Map<String, dynamic>>();
    var open = 0, second = false;
    Future<void> start(Cancellation token) async {
      open++;
      try {
        final result = await ask(token);
        if (!answer.isCompleted) answer.complete(result);
      } catch (e, trace) {
        open--;
        if (answer.isCompleted) return;
        // Only silence is worth the other one; Quark's own answer counts at once.
        if (!(e is PlaybackFailure && e.kind == 'TIMEOUT') || second && open == 0)
          answer.completeError(e, trace);
      }
    }
    final later = Timer(secondRequestAfter, () { second = true; unawaited(start(both[1])); });
    unawaited(start(both[0]));
    try {
      return await answer.future;
    } finally {
      later.cancel();
      cancellation?.detach(stop);
      stop();
    }
  }

  Future<Map<String, dynamic>> _api(String path,
      {Map<String, dynamic>? body,
      Map<String, String> params = const {},
      Cancellation? cancellation,
      bool workspaceDelete = false}) async {
    // Only normal share reads and the bounded archive rescue operations.
    // Generic delete/copy/rename remain unavailable; GC has a scoped entrypoint.
    if (![
      'share/sharepage/token',
      'share/sharepage/detail',
      'file/download',
      'file',
      'file/sort',
      'share/sharepage/save',
      'task',
      'archive/preview_tree',
      'archive/unarchive'
    ].contains(path) && !(workspaceDelete && path == 'file/delete')) throw const PlaybackFailure('UNSUPPORTED_API');
    final query = {'pr': 'ucpro', 'fr': 'pc', ...params};
    Map<String, dynamic>? result;
    if (QuarkRelay.shareReads.contains(path) && relay.available) {
      try {
        result = await _request(relay.uri(path, query),
            body: body, cancellation: cancellation, relayToken: relay.token);
      } on PlaybackFailure catch (e) {
        // Quark's own answers (share gone, directory gone, refused) pass
        // through the relay unchanged; anything else is the relay failing.
        // A refusal keeps the kind a direct call gives for the same answer.
        if (e.kind == 'QUARK_REFUSED') throw const PlaybackFailure('NETWORK_FAILED');
        if (e.kind == 'SHARE_NOT_FOUND' || e.kind == 'DIRECTORY_NOT_FOUND' ||
            e.kind == 'LINK_BAD' || e.kind == 'CANCELLED') rethrow;
        cancellation?.check();
        relay.markDown(e.kind);
      }
    }
    Future<Map<String, dynamic>> direct(Cancellation? token) => _request(
        Uri.https('drive-pc.quark.cn', '/1/clouddrive/$path', query),
        body: body,
        cancellation: token);
    result ??= path == 'file/download'
        ? await _firstAnswer(direct, cancellation)
        : await direct(cancellation);
    if (result['status'] != 200 && result['code'] != 0) {
      searchTrace('quarkApiFailure',
          {'path': path, 'status': result['status'], 'code': result['code']});
      if ([401, 41001, 41017].contains(result['code']))
        throw const PlaybackFailure('AUTH_REQUIRED');
      throw const PlaybackFailure('RESOLVE_FAILED');
    }
    return result;
  }

  Future<String> beginLogin(Cancellation cancellation) async {
    final data = await _request(
        Uri.https('uop.quark.cn', '/cas/ajax/getTokenForQrcodeLogin', {
          'client_id': '532',
          'v': '1.2',
          'request_id': '${DateTime.now().microsecondsSinceEpoch}'
        }),
        cancellation: cancellation);
    final token = (data['data'] as Map?)?['members']?['token'];
    if (token is! String) throw const PlaybackFailure('AUTH_REQUIRED');
    return token;
  }

  Future<bool> pollLogin(String token, Cancellation cancellation, {void Function(String)? onStage}) async {
    final data = await _request(
        Uri.https('uop.quark.cn', '/cas/ajax/getServiceTicketByQrcodeToken', {
          'client_id': '532',
          'v': '1.2',
          'token': token,
          'request_id': '${DateTime.now().microsecondsSinceEpoch}'
        }),
        cancellation: cancellation);
    final ticket = qrTicket(data);
    if (ticket == null) return false;
    cancellation.check();
    onStage?.call('ticket_received');
    await exchangeLoginTicket(ticket, cancellation, onStage:onStage);
    return true;
  }

  static String? qrTicket(Map<String, dynamic> data) {
    final status = data['status'];
    if (status == 50004002) throw const PlaybackFailure('LOGIN_EXPIRED');
    if (status == 50004003) throw const PlaybackFailure('LOGIN_DENIED');
    if (status == 50004004) throw const PlaybackFailure('CANCELLED');
    final ticket = (data['data'] as Map?)?['members']?['service_ticket'];
    if (ticket is String && ticket.isNotEmpty) return ticket;
    if (status == 2000000 || status == 50004001) return null;
    throw const PlaybackFailure('LOGIN_STATUS_UNKNOWN');
  }

  Future<void> exchangeLoginTicket(String ticket, Cancellation cancellation, {void Function(String)? onStage}) async {
    await _load();
    onStage?.call('exchanging');
    final received = <String, Cookie>{};
    Map<String,dynamic>? response;
    try {
      response = await transport.request(Uri.https('pan.quark.cn', '/account/info', {'st':ticket,'lw':'scan'}),
        cancellation:cancellation, headers:{'User-Agent':ua,'Referer':'https://pan.quark.cn/',if(_cookies.isNotEmpty)'Cookie':_cookies.values.map((c)=>'${c.name}=${c.value}').join('; ')},
        cookies:(values){ for(final raw in values) {try {final c=Cookie.fromSetCookieValue(raw);received[c.name]=c;}catch(_){} } });
    } catch (_) {
      cancellation.check();
      // A Ticket is potentially one-use: never send it twice after an ambiguous response.
      if (received['__pus']?.value.isNotEmpty != true) throw const PlaybackFailure('LOGIN_EXCHANGE_UNKNOWN');
      try {
        response = await transport.request(Uri.https('pan.quark.cn','/account/info'), cancellation:cancellation,
          headers:{'User-Agent':ua,'Cookie':received.values.map((c)=>'${c.name}=${c.value}').join('; ')});
      } catch (_) {
        cancellation.check();
        throw const PlaybackFailure('LOGIN_EXCHANGE_UNKNOWN');
      }
    }
    cancellation.check();
    if (response['success'] != true || received['__pus']?.value.isNotEmpty != true)
      throw const PlaybackFailure('LOGIN_EXCHANGE_UNKNOWN');
    onStage?.call('persisting');
    final accepted = {..._cookies,...received};
    // Retry local persistence only; this never replays Ticket redemption.
    for(var attempt=0;attempt<2;attempt++) {
      cancellation.check();
      try {
        await platform.invokeMethod('writeQuarkCookies',accepted.values.map((c)=>c.toString()).toList());
        final stored=await platform.invokeListMethod<String>('readQuarkCookies')??[];
        if(!stored.any((raw){try{final c=Cookie.fromSetCookieValue(raw);return c.name=='__pus'&&c.value==received['__pus']!.value;}catch(_){return false;}}))
          throw const PlaybackFailure('LOGIN_STORAGE_FAILED');
        cancellation.check();
        _cookies..clear()..addAll(accepted);
        _loaded=true;
        return;
      } catch (_) {
        cancellation.check();
        if(attempt==1) throw const PlaybackFailure('LOGIN_STORAGE_FAILED');
      }
    }
  }

  Future<String?> workspaceAccount() async {
    await _load();
    final user = _cookies['__pus']?.value;
    return user == null || user.isEmpty ? null : sha256.convert(utf8.encode(user)).toString();
  }
  Future<bool> loggedIn() async {
    await _load();
    return _cookies.containsKey('__pus');
  }

  Future<Map<String, dynamic>> archiveApi(
      String path, Cancellation cancellation,
      {Map<String, dynamic>? body,
      Map<String, String> params = const {}}) async {
    cancellation.check();
    if (!await loggedIn()) throw const PlaybackFailure('AUTH_REQUIRED');
    return _api(path, body: body, params: params, cancellation: cancellation);
  }

  /// Receipt-sensitive serial submissions only. Existing movie/read APIs keep
  /// their behavior. A parsed rejection is distinct from a lost HTTP response.
  Future<Map<String, dynamic>> archiveSubmission(String path,
      Cancellation cancellation, Map<String, dynamic> body) async {
    cancellation.check();
    if (!['share/sharepage/save', 'archive/unarchive'].contains(path))
      throw const PlaybackFailure('UNSUPPORTED_API');
    if (!await loggedIn()) throw const PlaybackFailure('AUTH_REQUIRED');
    final result = await _request(Uri.https('drive-pc.quark.cn',
      '/1/clouddrive/$path', {'pr':'ucpro','fr':'pc'}), body:body,
      cancellation:cancellation);
    if (result['status'] is num && result['code'] is num &&
        (result['status'] != 200 || result['code'] != 0)) {
      final data = result['data'];
      if (data is Map && data['task_id'] is String && (data['task_id'] as String).isNotEmpty)
        throw const PlaybackFailure('ARCHIVE_RESPONSE_CONFLICT');
      throw const PlaybackFailure('ARCHIVE_BUSINESS_REJECTED');
    }
    return result;
  }

  /// GC only: exact registered job, current account, verified owned root/child.
  /// archiveApi('file/delete') remains forbidden to ordinary callers.
  Future<void> deleteWorkspaceJob({required String account,
      required String rootFid, required String jobFid, required String jobName,
      required Cancellation cancellation,
      required Future<bool> Function() stillCollectable, String? parentRootFid, String? workName}) async {
    cancellation.check();
    if (rootFid.isEmpty || jobFid.isEmpty || rootFid == jobFid ||
        !RegExp(r'^job_[0-9]+$').hasMatch(jobName) ||
        await workspaceAccount() != account) throw const PlaybackFailure('GC_SCOPE_INVALID');
    ShareFile scope(String parent) => ShareFile(
      share: const ShareCandidate(shareId:'owned', name:cloudFolder),
      id:parent, parentId:parent, name:'', size:0, accountOwned:true);
    final global=parentRootFid??rootFid;
    final roots = await listOwned(scope('0'), cancellation);
    if (!roots.any((f)=>f.id==global && f.parentId=='0' && f.directory && f.name==cloudFolder))
      throw const PlaybackFailure('GC_SCOPE_INVALID');
    if(parentRootFid!=null){final works=await listOwned(scope(global),cancellation);
      if(workName==null||!works.any((f)=>f.id==rootFid&&f.parentId==global&&f.directory&&f.name==workName))throw const PlaybackFailure('GC_SCOPE_INVALID');}
    final children = await listOwned(scope(rootFid), cancellation);
    if (!children.any((f)=>f.id==jobFid && f.parentId==rootFid && f.directory && f.name==jobName))
      throw const PlaybackFailure('GC_SCOPE_INVALID');
    cancellation.check();
    if (await workspaceAccount()!=account || !await stillCollectable())
      throw const PlaybackFailure('GC_SCOPE_CHANGED');
    await _deleteChild(rootFid, jobFid, cancellation);
  }

  /// Cleanup only: the folder of one work, made by this app, with nothing in it.
  Future<void> deleteEmptyWork({required String account, required String rootFid,
      required String workFid, required String workName, required Cancellation cancellation}) async {
    ShareFile scope(String parent) => ShareFile(
      share: const ShareCandidate(shareId:'owned', name:cloudFolder),
      id:parent, parentId:parent, name:'', size:0, accountOwned:true);
    cancellation.check();
    if (rootFid.isEmpty || workFid.isEmpty || rootFid == workFid || workName.isEmpty ||
        await workspaceAccount() != account) throw const PlaybackFailure('GC_SCOPE_INVALID');
    final roots = await listOwned(scope('0'), cancellation);
    if (!roots.any((f)=>f.id==rootFid && f.parentId=='0' && f.directory && f.name==cloudFolder))
      throw const PlaybackFailure('GC_SCOPE_INVALID');
    final works = await listOwned(scope(rootFid), cancellation);
    if (!works.any((f)=>f.id==workFid && f.parentId==rootFid && f.directory && f.name==workName))
      throw const PlaybackFailure('GC_SCOPE_INVALID');
    // Last look right before deleting: whatever is in there is kept.
    if ((await listOwned(scope(workFid), cancellation)).isNotEmpty || await workspaceAccount() != account)
      throw const PlaybackFailure('GC_SCOPE_CHANGED');
    await _deleteChild(rootFid, workFid, cancellation);
  }

  /// Callers have proven that [fid] is this app's own folder in [parent].
  Future<void> _deleteChild(String parent, String fid, Cancellation cancellation) async {
    final result = await _api('file/delete', workspaceDelete:true,
      cancellation:cancellation,
      body:{'action_type':2,'filelist':[fid],'exclude_fids':[]});
    bool success(Map data) => (data['status']==200 || data['code']==0) &&
      (data['status']==null || data['status']==200) && (data['code']==null || data['code']==0);
    if (!success(result)) throw const PlaybackFailure('GC_DELETE_FAILED');
    final task = (result['data'] as Map?)?['task_id'];
    if (task != null) {
      if (task is! String || task.isEmpty) throw const PlaybackFailure('GC_DELETE_FAILED');
      var complete=false;
      for(var i=0;i<6;i++) {
        cancellation.check();
        final response=await archiveApi('task',cancellation,params:{'task_id':task,'retry_index':'$i'});
        final data=response['data'];
        if (!success(response) || data is! Map || data['task_id']!=task)
          throw const PlaybackFailure('GC_DELETE_FAILED');
        if(data['status']==2){complete=true;break;}
        if(data['status']==3) throw const PlaybackFailure('GC_DELETE_FAILED');
        await Future<void>.delayed(const Duration(milliseconds:300));
      }
      if(!complete) throw WorkspaceDeletePending(task);
    }
    final remaining=await listOwned(ShareFile(
      share: const ShareCandidate(shareId:'owned', name:cloudFolder),
      id:parent, parentId:parent, name:'', size:0, accountOwned:true),cancellation);
    if(remaining.any((f)=>f.id==fid)) throw const PlaybackFailure('GC_DELETE_NOT_CONFIRMED');
  }

  /// Only the exact saved intermediate ZIP may be deleted; never its scope/output.
  Future<void> deletePreparedZip(ShareFile media, String account, Cancellation token,
      {required Future<void> Function(String?) receipt}) async {
    final proof=media.provenance;
    if(!media.accountOwned||proof==null||proof.savedArchiveFid.isEmpty||proof.savedArchiveFid==media.id||
      proof.savedArchiveFid==proof.generatedFid||proof.scopeFid.isEmpty||await workspaceAccount()!=account)
      throw const PlaybackFailure('GC_SCOPE_INVALID');
    final context=ShareFile(share:media.share,id:proof.scopeFid,parentId:proof.scopeFid,name:'',size:0,accountOwned:true);
    final rows=await listOwned(context,token);
    final zip=rows.where((r)=>r.id==proof.savedArchiveFid).singleOrNull;
    if(zip==null)return;
    if(zip.directory||zip.parentId!=proof.scopeFid||!zip.name.toLowerCase().endsWith('.zip')||
      !rows.any((r)=>r.id==proof.generatedFid&&r.directory))throw const PlaybackFailure('GC_SCOPE_INVALID');
    token.check();if(await workspaceAccount()!=account)throw const PlaybackFailure('AUTH_REQUIRED');
    final result=await _api('file/delete',workspaceDelete:true,cancellation:token,
      body:{'action_type':2,'filelist':[zip.id],'exclude_fids':[]});
    if((result['status']!=null&&result['status']!=200)||(result['code']!=null&&result['code']!=0))throw const PlaybackFailure('GC_DELETE_FAILED');
    final task=(result['data'] as Map?)?['task_id'];
    await receipt(task is String?task:null);
  }

  Future<Map<String, dynamic>> archiveShareAccess(
      ShareFile file, Cancellation cancel) async {
    final token = await _token(file.share, cancel);
    final row = (await _folder(file.share, token, file.parentId, cancel))
        .where((r) => '${r['fid']}' == file.id)
        .firstOrNull;
    if (row == null || row['share_fid_token'] is! String)
      throw const PlaybackFailure('LINK_BAD');
    return {'stoken': token, 'fileToken': row['share_fid_token']};
  }

  Future<List<ShareFile>> listOwned(
      ShareFile context, Cancellation cancel) async {
    final files = <ShareFile>[];
    for (var page = 1; page <= 4; page++) {
      final result = await archiveApi('file/sort', cancel, params: {
        'pdir_fid': context.parentId,
        '_page': '$page',
        '_size': '50'
      });
      if((result['status']!=null&&result['status']!=200)||(result['code']!=null&&result['code']!=0)||
        result['data'] is! Map || (result['data'] as Map)['list'] is! List)
        throw const PlaybackFailure('DIRECTORY_PARTIAL');
      final rows = ((result['data'] as Map?)?['list'] as List? ?? [])
          .whereType<Map>()
          .toList();
      for (final row in rows) {
        final f = _file(context.share, context.parentId, row);
        files.add(ShareFile(
            share: f.share,
            id: f.id,
            parentId: '${row['pdir_fid'] ?? f.parentId}',
            name: f.name,
            size: f.size, videoWidth:f.videoWidth,videoHeight:f.videoHeight,
            duration: f.duration,
            directory: f.directory,
            accountOwned: true,
            provenance: context.provenance,
            ancestorFids: context.ancestorFids,
            path:
                '${context.path.substring(0, context.path.lastIndexOf('/') + 1)}${f.name}'));
      }
      if (rows.length < 50) return files;
    }
    throw const PlaybackFailure('SHARE_TOO_LARGE');
  }

  Future<List<ShareFile>> listResource(ShareFile file, Cancellation cancel) =>
      file.accountOwned
          ? listOwned(file, cancel)
          : listShare(file.share, parent: file.parentId, cancellation: cancel);

  Future<String> _token(ShareCandidate share, Cancellation cancellation) async {
    final result = await _api('share/sharepage/token',
        body: {'pwd_id': share.shareId, 'passcode': share.password},
        cancellation: cancellation);
    final token = (result['data'] as Map?)?['stoken'];
    if (token is! String || token.isEmpty)
      throw const PlaybackFailure('LINK_LOCKED');
    return token;
  }

  Future<List<Map>> _folder(ShareCandidate share, String token, String parent,
      Cancellation cancellation) async {
    final entries = <Map>[];
    await for (final page in _folderPages(share, token, parent, cancellation)) {
      entries.addAll(page);
    }
    return entries;
  }

  Stream<List<Map>> _folderPages(ShareCandidate share, String token,
      String parent, Cancellation cancellation) async* {
    for (var page = 1; page <= 200; page++) {
      cancellation.check();
      final data = await _api('share/sharepage/detail',
          params: {
            'pwd_id': share.shareId,
            'stoken': token,
            'pdir_fid': parent,
            '_page': '$page',
            '_size': '50',
            'force': '0',
            '_sort': 'file_type:asc,file_name:asc'
          },
          cancellation: cancellation);
      final items = ((data['data'] as Map?)?['list'] as List? ?? [])
          .whereType<Map>()
          .toList();
      searchTrace('quarkPage', {
        'shareKey': searchShareKey(share.shareId),
        'root': parent == '0',
        'page': page,
        'entries': items.length,
        'directories': items.where((f) => f['dir'] == true).length
      });
      yield items;
      if (items.length < 50) return;
    }
    throw const PlaybackFailure('SHARE_TOO_LARGE');
  }

  ShareFile _file(ShareCandidate share, String parent, Map value) => ShareFile(
      share: share,
      id: '${value['fid']}',
      parentId: parent,
      name: '${value['file_name'] ?? ''}',
      videoWidth:(value['video_width'] as num?)?.toInt()??0,videoHeight:(value['video_height'] as num?)?.toInt()??0,
          size: (value['size'] as num? ?? 0).toInt(),
      duration: (value['duration'] as num? ?? 0).toDouble(),
      directory: value['dir'] == true,
      modified: DateTime.fromMillisecondsSinceEpoch(
          (value['updated_at'] as num? ?? 0).toInt()));

  /// Frozen Inspector limits: eight pages, 200 entries, depth five. Directory
  /// context travels with the file, not just the current share title.
  Future<List<ShareFile>> inspectMovie(
      ShareCandidate share, Cancellation cancel, int Function(String) priority,
      {bool Function(List<ShareFile>)? stopWhen}) async {
    final token = await _token(share, cancel),
        queue = <(String, String, int, int)>[('0', '', 1, 0)],
        files = <ShareFile>[],
        seen = <String>{};
    var requests = 0;
    for (; queue.isNotEmpty && requests < 8 && files.length < 200; requests++) {
      cancel.check();
      queue.sort((a, b) => priority(b.$2).compareTo(priority(a.$2)));
      final (parent, path, page, depth) = queue.removeAt(0);
      if (!seen.add('$parent:$page')) continue;
      final data = await _api('share/sharepage/detail',
          params: {
            'pwd_id': share.shareId,
            'stoken': token,
            'pdir_fid': parent,
            '_page': '$page',
            '_size': '50',
            'force': '0',
            '_sort': 'file_type:asc,file_name:asc'
          },
          cancellation: cancel);
      final rows = ((data['data'] as Map?)?['list'] as List? ?? [])
          .whereType<Map>()
          .toList();
      searchTrace('movieDirectoryPage', {
        'shareKey': searchShareKey(share.shareId),
        'path': path,
        'page': page,
        'depth': depth,
        'entries': rows.length
      });
      if (rows.length == 50) queue.add((parent, path, page + 1, depth));
      for (final row in rows) {
        if (files.length >= 200) break;
        final f = _file(share, parent, row), fullPath = '$path/${f.name}';
        _inspectionContexts.removeWhere((_, v) =>
            DateTime.now().difference(v.$3) > const Duration(seconds: 60));
        if (!f.directory && row['share_fid_token'] is String) {
          if (_inspectionContexts.length >= 200)
            _inspectionContexts.remove(_inspectionContexts.keys.first);
          _inspectionContexts[f.identity.id] = (token, row, DateTime.now());
        }
        files.add(ShareFile(
            share: share,
            id: f.id,
            parentId: parent,
            name: f.name,
            size: f.size, videoWidth:f.videoWidth,videoHeight:f.videoHeight,
            duration: f.duration,
            path: fullPath,
            directory: f.directory,
            modified: f.modified));
        if (f.directory && depth < 5) queue.add((f.id, fullPath, 1, depth + 1));
      }
      if (stopWhen?.call(files) == true) break;
    }
    searchTrace('movieTraversalEnd', {
      'shareKey': searchShareKey(share.shareId),
      'obtained': files.length,
      'requests': requests,
      'pendingDirectories': queue.length,
      'stopReason': queue.isEmpty
          ? 'EXHAUSTED'
          : files.length >= 200
              ? 'ENTRY_BUDGET'
              : requests >= 8
                  ? 'PAGE_BUDGET'
                  : 'QUALIFIED_EARLY_STOP'
    });
    return files;
  }

  /// One selected serial directory only; partial listings never erase history.
  Future<SerialDirectoryListing> listSerialDirectory(ShareCandidate share,
      String parent,String path,Cancellation cancel,{int maxPages=4}) async {
    final account=await workspaceAccount();
    final accessKey='$account:${share.checkKey}';
    final cached=_directoryAccess[accessKey];
    final token=cached!=null && DateTime.now().difference(cached.$2)<const Duration(seconds:30) ? cached.$1 : await _token(share,cancel);
    if(_directoryAccess.length>=64)_directoryAccess.remove(_directoryAccess.keys.first);
    _directoryAccess[accessKey]=(token,DateTime.now());
    final files=<ShareFile>[];
    var pages=0;
    try {
    await for(final rows in _folderPages(share,token,parent,cancel)) {
      cancel.check();pages++;
      for(final row in rows){final f=_file(share,parent,row);
        if(row['share_fid_token'] is String&&!f.directory){
          if(_inspectionContexts.length>=200)_inspectionContexts.remove(_inspectionContexts.keys.first);
          _inspectionContexts[f.identity.id]=(token,row,DateTime.now());
        }
        files.add(ShareFile(share:share,id:f.id,parentId:parent,name:f.name,size:f.size,videoWidth:f.videoWidth,videoHeight:f.videoHeight,
          duration:f.duration,directory:f.directory,modified:f.modified,path:'$path/${f.name}'));
      }
      if(rows.length<50)return SerialDirectoryListing(files,pages:pages);
      if(pages>=maxPages.clamp(1,4))return SerialDirectoryListing(files,complete:false,pages:pages);
    }
    return SerialDirectoryListing(files,pages:pages);
    } catch(_) {_directoryAccess.remove(accessKey);rethrow;}
  }

  Future<List<ShareFile>> listShare(ShareCandidate share,
      {String parent = '0', Cancellation? cancellation}) async {
    final cancel = cancellation ?? Cancellation(),
        token = await _token(share, cancel);
    final rows = await _folder(share, token, parent, cancel);
    for (final row in rows) {
      final f = _file(share, parent, row);
      if (row['share_fid_token'] is String && !f.directory) {
        if (_inspectionContexts.length >= 200)
          _inspectionContexts.remove(_inspectionContexts.keys.first);
        _inspectionContexts[f.identity.id] = (token, row, DateTime.now());
      }
    }
    return rows.map((d) => _file(share, parent, d)).toList();
  }

  Future<List<ShareFile>> videos(
      ShareCandidate share, Cancellation cancel) async {
    final result = <ShareFile>[];
    await for (final batch in videoBatches(share, cancel)) {
      result.addAll(batch);
    }
    return result;
  }

  /// Publish each directory page immediately. Consumers can stop as soon as
  /// useful files are found, without traversing unrelated folders or pages.
  Stream<List<ShareFile>> videoBatches(
      ShareCandidate share, Cancellation cancel) async* {
    final token = await _token(share, cancel), queue = ['0'], seen = <String>{};
    while (queue.isNotEmpty) {
      cancel.check();
      if (seen.length >= 120) throw const PlaybackFailure('SHARE_TOO_LARGE');
      final parent = queue.removeAt(0);
      if (!seen.add(parent)) continue;
      await for (final entries in _folderPages(share, token, parent, cancel)) {
        cancel.check();
        final batch = <ShareFile>[];
        for (final d in entries) {
          final f = _file(share, parent, d);
          if (f.directory) {
            queue.add(f.id);
          } else if (f.isVideo) {
            batch.add(f);
          }
        }
        if (batch.isNotEmpty) yield batch;
      }
    }
  }

  Future<ResolvedMedia> resolveShare(
      ShareFile file, Cancellation cancel) => _resolveShare(file, cancel);

  /// Explicit user rescue only; caller must prove video tracks before playback.
  Future<ResolvedMedia> resolveManualFile(ShareFile file, Cancellation cancel) =>
      _resolveShare(file, cancel, manualExtensionOverride: true);

  Future<ResolvedMedia> _resolveShare(ShareFile file, Cancellation cancel,
      {bool manualExtensionOverride = false}) async {
    await _load();
    if (!_cookies.containsKey('__pus'))
      throw const PlaybackFailure('AUTH_REQUIRED');
    final hint = _inspectionContexts[file.identity.id];
    final freshHint = hint != null &&
        DateTime.now().difference(hint.$3) < const Duration(seconds: 60);
    final token = file.accountOwned
        ? ''
        : freshHint
            ? hint.$1
            : await _token(file.share, cancel);
    final current = file.accountOwned
        ? {
            'fid': file.id,
            'file_name': file.name,
            'size': file.size,
            'duration': file.duration,
          }
        : freshHint
            ? hint.$2
            : (await _folder(file.share, token, file.parentId, cancel))
                .where((d) => '${d['fid']}' == file.id)
                .firstOrNull;
    if (current == null ||
        !file.accountOwned && current['share_fid_token'] is! String)
      throw const PlaybackFailure('LINK_BAD');
    final result = await _api('file/download',
        body: {
          'fids': [file.id],
          if (!file.accountOwned) 'pwd_id': file.share.shareId,
          if (!file.accountOwned) 'stoken': token,
          if (!file.accountOwned) 'fids_token': [current['share_fid_token']]
        },
        cancellation: cancel).onError<PlaybackFailure>((e, trace) => Error.throwWithStackTrace(
            // For a saved file the caller then looks in its folder to be sure.
            e.kind != 'FILE_NOT_FOUND' ? e : PlaybackFailure(file.accountOwned ? 'LINK_BAD' : 'NETWORK_FAILED'), trace));
    final data = result['data'];
    final download = data is List
        ? data.whereType<Map>().firstOrNull
        : data is Map
            ? data
            : null;
    final url = Uri.tryParse('${download?['download_url'] ?? ''}');
    if (url == null || url.scheme != 'https' || url.host.isEmpty)
      throw const PlaybackFailure('RESOLVE_FAILED');
    final row = _file(file.share, file.parentId, current);
    final fresh = ShareFile(
        share: row.share,
        id: row.id,
        parentId: row.parentId,
        name: row.name,
        size: row.size,
        duration: row.duration,
        path: file.path,
        accountOwned: file.accountOwned,
        provenance: file.provenance,
        ancestorFids: file.ancestorFids);
    if (fresh.size <= 0 || (!fresh.isVideo && !manualExtensionOverride))
      throw const PlaybackFailure('RESOLVE_FAILED');
    final scopedCookies = url.host.endsWith('.quark.cn')
        ? _cookies.values
            .where((c) {
              final domain = (c.domain ?? '')
                  .replaceFirst(RegExp(r'^\.'), '')
                  .toLowerCase();
              return domain.isNotEmpty &&
                  (url.host == domain || url.host.endsWith('.$domain')) &&
                  url.path.startsWith(c.path ?? '/') &&
                  (c.expires == null || c.expires!.isAfter(DateTime.now()));
            })
            .map((c) => '${c.name}=${c.value}')
            .join('; ')
        : '';
    return ResolvedMedia(
        file: fresh,
        upstream: url,
        headers: {
          'User-Agent': ua,
          'Referer': 'https://pan.quark.cn/',
          if (scopedCookies.isNotEmpty) 'Cookie': scopedCookies,
        },
        refresh: (c) => manualExtensionOverride ? resolveManualFile(fresh, c) : resolveShare(fresh, c));
  }
}
