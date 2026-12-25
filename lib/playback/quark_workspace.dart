import '../app_identity.dart';
import 'dart:math';
import 'scope_creation.dart';
import 'pansou.dart';
import 'discovery_storage.dart';
import 'quark_resolver.dart';
import 'resource.dart';
import 'search_trace.dart';

/// Exact created fids only. Existing similarly named user folders are never GC'd.
class QuarkWorkspace {
  final QuarkShareResolver quark;
  final ResourceDiscoveryStorage storage;
  QuarkWorkspace(this.quark, this.storage);
  static const registryKey = 'quark-workspace:v243';
  Future<String> _key() async { final account = await quark.workspaceAccount(); if (account == null) throw const PlaybackFailure('AUTH_REQUIRED'); return '$registryKey:$account'; }
  Future<Map<String, dynamic>> _registry() async => await storage.read(await _key()) ?? {};
  /// Fresh installation root creation is journaled before the request.
  /// A lost receipt never authorizes another create, or adoption by filename.
  Future<String> ensureRoot(Cancellation token) async {
    final account=await quark.workspaceAccount();if(account==null)throw const PlaybackFailure('AUTH_REQUIRED');
    final key='$registryKey:$account';final registry=await storage.readCritical(key)??{};
    final listing=await ScopeCreation(quark,storage).stableList('0',token);
    final existing=registry['rootFid'] ?? registry['rootCreateReceipt'];
    if(existing is String && listing.rows.any((r)=>r['fid']==existing && r['dir']==true && r['file_name']==cloudFolder)) { registry['rootFid']=existing; await storage.write(key,registry);return existing; }
    // A confirmed folder that is no longer there was deleted by hand: start again.
    if(registry['rootCreateIntent']==true && existing is! String)throw const PlaybackFailure('ARCHIVE_SCOPE_UNCERTAIN');
    // Another device on the same account may have created the shared root.
    // Adopting it as a parent is safe: works and jobs are still owned only by
    // creation receipt, and cleanup only touches this device's own jobs.
    final shared=listing.rows.where((r)=>r['dir']==true && r['file_name']==cloudFolder).toList();
    if(shared.length==1 && shared.single['fid'] is String) { registry['rootFid']=shared.single['fid']; await storage.write(key,registry); return shared.single['fid'] as String; }
    if(shared.isNotEmpty || listing.rows.any((r)=>r['file_name']==cloudFolder))throw const PlaybackFailure('ARCHIVE_SCOPE_CONFLICT');
    registry['rootCreateIntent']=true;await storage.write(key,registry);
    final response=await quark.archiveApi('file',token,body:{'pdir_fid':'0','file_name':'','dir_path':'/$cloudFolder','dir_init_lock':false});
    final data=response['data'];final fid=data is Map?data['fid']:null;
    registry['rootCreateReceipt']=fid;await storage.write(key,registry);
    if(fid is! String || fid.isEmpty || await quark.workspaceAccount()!=account)throw const PlaybackFailure('ARCHIVE_SCOPE_UNCERTAIN');
    final after=await _listingWith('0',fid,token);
    if(!after.rows.any((r)=>r['fid']==fid && r['dir']==true && r['file_name']==cloudFolder))throw const PlaybackFailure('ARCHIVE_SCOPE_UNCERTAIN');
    registry['rootFid']=fid;await storage.write(key,registry);return fid;
  }
  /// Work folder identity comes from the creation receipt, never a name match.
  Future<void> ensureWork(String content, String title, String year, Cancellation token) async {
    final global=await ensureRoot(token),account=await quark.workspaceAccount();
    final key='$registryKey:$account',registry=await storage.readCritical(key)??{};
    final works=Map<String,dynamic>.from(registry['works']??{});
    var row=Map<String,dynamic>.from(works[content]??{});
    final listing=await ScopeCreation(quark,storage).stableList(global,token);
    final fid=row['fid'];
    if(fid is String && listing.rows.any((r)=>r['fid']==fid&&r['dir']==true&&r['file_name']==row['name'])) {
      // In use again: the cleanup of empty folders leaves it alone for now.
      works[content]={...row,'usedAt':DateTime.now().toUtc().toIso8601String()};registry['works']=works;
      await storage.write(key,registry);
      return;
    }
    // Deleted (or renamed) by hand after it was confirmed: make a new one.
    if(fid is String)row={};
    if(row['intent']==true)throw const PlaybackFailure('ARCHIVE_SCOPE_UNCERTAIN');
    final clean=title.replaceAll(RegExp(r'[\\/:*?"<>|\x00-\x1f]'),'_').trim();
    var name='${clean.isEmpty?'作品':clean} ($year)';
    // A folder of that name from another device stays theirs: use this
    // device's own tagged folder beside it instead of refusing to save.
    if(listing.rows.any((r)=>r['file_name']==name)) {
      final tag=registry['deviceTag'] is String ? registry['deviceTag'] as String
          : (Random.secure().nextInt(0xffff)+1).toRadixString(16).padLeft(4,'0');
      if(registry['deviceTag']!=tag){registry['deviceTag']=tag;await storage.write(key,registry);}
      name='$name [$tag]';
      if(listing.rows.any((r)=>r['file_name']==name))throw const PlaybackFailure('ARCHIVE_SCOPE_CONFLICT');
    }
    row.addAll({'intent':true,'name':name,'parent':global,'usedAt':DateTime.now().toUtc().toIso8601String()});works[content]=row;registry['works']=works;await storage.write(key,registry);
    final result=await quark.archiveApi('file',token,body:{'pdir_fid':'0','file_name':'','dir_path':'/$cloudFolder/$name','dir_init_lock':false});
    row['fid']=(result['data'] as Map?)?['fid'];await storage.write(key,registry);
    if(await quark.workspaceAccount()!=account || row['fid'] is! String)throw const PlaybackFailure('ARCHIVE_SCOPE_UNCERTAIN');
    final after=await _listingWith(global,row['fid'] as String,token);
    if(!after.rows.any((r)=>r['fid']==row['fid']&&r['dir']==true&&r['file_name']==name))throw const PlaybackFailure('ARCHIVE_SCOPE_UNCERTAIN');
  }
  /// A folder Quark just created can take a moment to show in its parent's
  /// listing; read again a few times before calling the creation uncertain.
  Future<ScopeListing> _listingWith(String parent,String fid,Cancellation token,
      {Duration settle=const Duration(milliseconds:800)}) async {
    var listing=await ScopeCreation(quark,storage).stableList(parent,token,settleReads:2,settle:settle);
    for(var attempt=0;attempt<3 && !listing.rows.any((r)=>r['fid']==fid);attempt++) {
      await Future<void>.delayed(settle);
      token.check();
      listing=await ScopeCreation(quark,storage).stableList(parent,token,settleReads:2,settle:settle);
    }
    return listing;
  }
  static bool registeredRoot(Map registry,String content,Object? root) => registry['rootFid']==root ||
    (registry['works'] as Map?)?[content] is Map && ((registry['works'] as Map)[content] as Map)['fid']==root;
  Future<String> createJob(String movieKey, Cancellation token, {String? journalKey, bool requireFresh = false}) async {
    // Serial callers must use ScopeCreation's durable receipt protocol.
    if(requireFresh)throw const PlaybackFailure('ARCHIVE_SCOPE_PROTOCOL_REQUIRED');
    var registry = await _registry();
    var root = registry['rootFid'];
    final context = ShareFile(share: const ShareCandidate(shareId: 'owned', name: cloudFolder), id: '0', parentId: '0', name: '', size: 0, path: '/', accountOwned: true);
    final folders = await quark.listOwned(context, token);
    if (root == null || !folders.any((f) => f.id == root && f.directory && f.name == cloudFolder)) {
      root = folders.where((f) => f.directory && f.name == cloudFolder).firstOrNull?.id;
      if (root == null) {
        final created = await quark.archiveApi('file', token, body: {'pdir_fid': '0', 'file_name': '', 'dir_path': '/$cloudFolder', 'dir_init_lock': false});
        root = (created['data'] as Map?)?['fid'];
        if (root is! String || root.isEmpty) throw const PlaybackFailure('WORKSPACE_ROOT_MISSING');
      }
      registry['rootFid'] = root;
      await storage.write(await _key(), registry);
    }
    final name = 'job_${DateTime.now().microsecondsSinceEpoch}';
    final rootContext = ShareFile(share: context.share, id: root, parentId: root,
      name: '', size: 0, path: '/$cloudFolder/', accountOwned: true);
    final before = requireFresh ? await quark.listOwned(rootContext, token) : <ShareFile>[];
    final created = await quark.archiveApi('file', token, body: {'pdir_fid': '0', 'file_name': '', 'dir_path': '/$cloudFolder/$name', 'dir_init_lock': false});
    final fid = (created['data'] as Map?)?['fid'];
    if (fid is! String || fid.isEmpty || fid == root) throw const PlaybackFailure('WORKSPACE_JOB_MISSING');
    registry = await _registry();
    final jobs = Map<String, dynamic>.from(registry['jobs'] ?? {});
    var actualName = name;
    if (requireFresh) {
      if (jobs.containsKey(fid) || before.any((f) => f.id == fid))
        throw const PlaybackFailure('ARCHIVE_SCOPE_CONFLICT');
      final after = await quark.listOwned(rootContext, token);
      final owned = after.where((f) => f.id == fid && f.parentId == root && f.directory).toList();
      if (owned.length != 1) throw const PlaybackFailure('ARCHIVE_SCOPE_UNCERTAIN');
      actualName = owned.single.name;
    }
    jobs[fid] = {'fid': fid, 'rootFid': root, 'name': actualName, 'movieKey': movieKey, 'createdByLauncher': true, 'journalKey': journalKey, 'state': 'ACTIVE', 'lastUsed': DateTime.now().toUtc().toIso8601String()};
    registry['jobs'] = jobs; await storage.write(await _key(), registry); return fid;
  }
  Future<void> touch(String fid, String state) async {
    final registry = await _registry(), jobs = Map<String, dynamic>.from((await _registry())['jobs'] ?? {});
    final row = jobs[fid]; if (row is! Map || row['createdByLauncher'] != true) return;
    row['state'] = state; row['lastUsed'] = DateTime.now().toUtc().toIso8601String(); registry['jobs'] = jobs; await storage.write(await _key(), registry);
  }
  /// A save that was cut off goes on in its folder: it is in use again.
  Future<void> renew(String fid) async {
    final registry = await _registry(), row = (registry['jobs'] as Map?)?[fid];
    if (row is! Map || row['createdByLauncher'] != true) return;
    row['lastUsed'] = DateTime.now().toUtc().toIso8601String();
    await storage.write(await _key(), registry);
  }
  /// A saved file unused for this long is deleted; shortened by trial builds only.
  static const keepUnused = Duration(minutes: int.fromEnvironment('KEEP_UNUSED_MINUTES', defaultValue: 30 * 24 * 60));
  /// Unused for that long. PLAYING is then left over from a device switched off
  /// while playing, and the others from a save that was cut off and never taken
  /// up again: a save that goes on is [renew]ed.
  static bool collectable(Map row, DateTime now) {
    final used = DateTime.tryParse('${row['lastUsed']}'), retry = DateTime.tryParse('${row['cleanupRetry']}');
    return row['createdByLauncher'] == true && const ['IDLE', 'PLAYING', 'ACTIVE', 'PENDING_SERVER_TASK', 'QUARANTINED_UNKNOWN'].contains(row['state']) &&
        used != null && now.difference(used) >= keepUnused && (retry == null || !retry.isAfter(now));
  }
  /// The saved file in folder [fid] was deleted from the drive. What was sent for
  /// it no longer counts, so the same source can be saved again. The folder keeps
  /// its own record and goes with the usual cleanup.
  Future<void> releaseGone(String fid) async {
    final registry = await _registry(), jobs = Map<String, dynamic>.from(registry['jobs'] ?? {});
    final row = jobs[fid];
    if (row is! Map || row['createdByLauncher'] != true) return;
    if (row['journalKey'] is String) await storage.write(row['journalKey'], {});
    jobs[fid] = {...row, 'journalKey': null, 'state': 'IDLE'};
    registry['jobs'] = jobs;
    await storage.write(await _key(), registry);
  }
  /// The folder left the drive: its record goes, so it does not stand in the
  /// way of the others.
  Future<void> _forget(String fid) async {
    final registry = await _registry(), jobs = Map<String, dynamic>.from(registry['jobs'] ?? {});
    final row = jobs.remove(fid);
    if (row is Map && row['journalKey'] is String) await storage.write(row['journalKey'], {});
    registry['jobs'] = jobs;
    await storage.write(await _key(), registry);
  }
  Future<void> collectOne(Cancellation token) async {
    final account = await quark.workspaceAccount();
    if(account == null) return;
    final registry = await _registry(), root = registry['rootFid'];
    if (root is! String || root.isEmpty) return;
    final jobs = Map<String, dynamic>.from(registry['jobs'] ?? {});
    final selected = jobs.values.whereType<Map>().where((r) => collectable(r, DateTime.now()) && r['movieKey'] is String && registeredRoot(registry,r['movieKey'],r['rootFid'])).firstOrNull;
    if (selected == null) {
      if (await _adoptBegun(account, registry, token)) return;
      return _collectEmptyWork(account, registry, root, jobs, token);
    }
    var outcome = 'postponed';
    try {
      outcome = await _collect(account, registry, root, jobs, selected, token);
    } finally {
      // One that cannot be deleted now does not hold back the others.
      if (outcome == 'postponed' && !token.cancelled && await quark.workspaceAccount() == account) {
        final latest = await _registry(), rows = Map<String, dynamic>.from(latest['jobs'] ?? {}), row = rows[selected['fid']];
        if (row is Map) {
          row['cleanupRetry'] = DateTime.now().toUtc().add(const Duration(days: 1)).toIso8601String();
          latest['jobs'] = rows;
          await storage.write(await _key(), latest);
        }
      }
      searchTrace('workspaceCleanup', {'outcome': outcome, 'cancelled': token.cancelled, 'job': selected['name'], 'lastUsed': selected['lastUsed']});
    }
  }
  /// A save cut off right after its folder was made, before that was registered:
  /// registered now with its old date, so the usual cleanup takes it next.
  Future<bool> _adoptBegun(String account, Map registry, Cancellation token) async {
    final begun = Map<String, dynamic>.from(registry['begun'] ?? {});
    final name = begun.keys.where((k) {
      final at = DateTime.tryParse('${begun[k]?['at']}');
      return at == null || DateTime.now().difference(at) >= keepUnused;
    }).firstOrNull;
    if (name == null) return false;
    final row = begun[name] as Map, root = row['rootFid'];
    final found = root is String && registeredRoot(registry, '${row['movieKey']}', root)
        ? (await ScopeCreation(quark, storage).stableList(root, token)).rows.where((r) => r['dir'] == true && r['file_name'] == name).firstOrNull
        : null;
    token.check();
    if (await quark.workspaceAccount() != account) return true;
    final latest = await _registry(), jobs = Map<String, dynamic>.from(latest['jobs'] ?? {});
    // Taken up again while the drive was read: registered by itself.
    if (found != null && !jobs.containsKey(found['fid'])) {
      jobs[found['fid']] = {'fid': found['fid'], 'rootFid': root, 'name': name, 'movieKey': row['movieKey'],
        'createdByLauncher': true, 'journalKey': row['journalKey'], 'state': 'ACTIVE', 'lastUsed': row['at']};
      latest['jobs'] = jobs;
    }
    latest['begun'] = {...?latest['begun'] as Map?}..remove(name);
    await storage.write(await _key(), latest);
    searchTrace('workspaceCleanup', {'outcome': found == null ? 'gone' : 'adopted', 'job': name});
    return true;
  }
  /// The folder of a work this app made and that holds nothing any more.
  Future<void> _collectEmptyWork(String account, Map registry, String root, Map jobs, Cancellation token) async {
    final now = DateTime.now(), works = Map<String, dynamic>.from(registry['works'] ?? {});
    bool before(Object? time, Duration age) {
      final at = DateTime.tryParse('$time');
      return at == null || now.difference(at) >= age;
    }
    final content = works.keys.where((k) {
      final row = works[k];
      return row is Map && row['fid'] is String && row['name'] is String && row['parent'] == root &&
          // A save makes this folder shortly before its first job.
          before(row['usedAt'], const Duration(minutes: 15)) && before(row['cleanupChecked'], const Duration(days: 1)) &&
          !jobs.values.any((j) => j is Map && j['rootFid'] == row['fid']);
    }).firstOrNull;
    if (content == null) return;
    final row = works[content] as Map, fid = row['fid'] as String;
    var outcome = 'kept';
    try {
      final creation = ScopeCreation(quark, storage);
      if (!(await creation.stableList(root, token)).rows.any((r) => r['fid'] == fid)) {
        outcome = 'gone';
      } else if ((await creation.stableList(fid, token)).rows.isEmpty) {
        await quark.deleteEmptyWork(account: account, rootFid: root, workFid: fid, workName: row['name'], cancellation: token);
        outcome = 'deleted';
      }
    } finally {
      if (!token.cancelled || outcome != 'kept') {
        final latest = await _registry(), rows = Map<String, dynamic>.from(latest['works'] ?? {});
        if (await quark.workspaceAccount() == account && rows[content] is Map && (rows[content] as Map)['fid'] == fid) {
          if (outcome == 'kept') {
            rows[content] = {...rows[content] as Map, 'cleanupChecked': now.toUtc().toIso8601String()};
          } else {
            rows.remove(content);
          }
          latest['works'] = rows;
          await storage.write(await _key(), latest);
        }
      }
      searchTrace('workspaceCleanup', {'outcome': outcome, 'cancelled': token.cancelled, 'work': row['name']});
    }
  }
  Future<String> _collect(String account, Map registry, String root, Map jobs, Map selected, Cancellation token) async {
    final jobRoot=selected['rootFid'] as String;
    final context = ShareFile(share: const ShareCandidate(shareId: 'owned', name: cloudFolder), id: jobRoot, parentId: jobRoot, name: '', size: 0, path: '/$cloudFolder/', accountOwned: true);
    final children = await quark.listOwned(context, token);
    if (selected['fid'] is String && !children.any((f) => f.id == selected['fid']) &&
        !(await ScopeCreation(quark, storage).stableList(jobRoot, token)).rows.any((r) => r['fid'] == selected['fid'])) {
      await _forget(selected['fid'] as String);
      return 'gone';
    }
    if (!children.any((f) => f.id == selected['fid'] && f.parentId == jobRoot && f.directory && f.name == selected['name'])) return 'postponed';
    token.check();
    final fid=selected['fid'],name=selected['name'];
    if(fid is! String || name is! String || fid==root || jobs[fid] != selected) return 'postponed';
    try {
    await quark.deleteWorkspaceJob(account:account,rootFid:jobRoot,jobFid:fid,jobName:name,
      parentRootFid:jobRoot==root?null:root,workName:jobRoot==root?null:(registry['works'] as Map?)?[selected['movieKey']]?['name'],
      cancellation:token,stillCollectable:() async {
        if(await quark.workspaceAccount()!=account) return false;
        final latest=await _registry(),row=(latest['jobs'] as Map?)?[fid];
        return latest['rootFid']==root && row is Map && row['fid']==fid &&
          row['rootFid']==jobRoot && registeredRoot(latest,selected['movieKey'],jobRoot) && row['name']==name && collectable(row,DateTime.now());
      });
    } on WorkspaceDeletePending catch(e) {
      if(await quark.workspaceAccount()!=account) return 'pending';
      final pendingRegistry=await _registry(),pendingJobs=Map<String,dynamic>.from(pendingRegistry['jobs']??{});
      final row=pendingJobs[fid];
      if(row is Map){row['state']='GC_DELETE_PENDING';row['deleteTaskId']=e.taskId;pendingRegistry['jobs']=pendingJobs;await storage.write(await _key(),pendingRegistry);}
      return 'pending';
    }
    if(await quark.workspaceAccount()!=account) return 'deleted';
    await _forget(fid);
    return 'deleted';
  }
}
