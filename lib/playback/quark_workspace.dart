import '../app_identity.dart';
import 'dart:math';
import 'scope_creation.dart';
import 'pansou.dart';
import 'discovery_storage.dart';
import 'quark_resolver.dart';
import 'resource.dart';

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
    if(registry['rootCreateIntent']==true)throw const PlaybackFailure('ARCHIVE_SCOPE_UNCERTAIN');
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
    final row=Map<String,dynamic>.from(works[content]??{});
    final listing=await ScopeCreation(quark,storage).stableList(global,token);
    final fid=row['fid'];
    if(fid is String && listing.rows.any((r)=>r['fid']==fid&&r['dir']==true&&r['file_name']==row['name']))return;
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
    row.addAll({'intent':true,'name':name,'parent':global});works[content]=row;registry['works']=works;await storage.write(key,registry);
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
  static bool collectable(Map row, DateTime now) {
    final used = DateTime.tryParse('${row['lastUsed']}');
    return row['createdByLauncher'] == true && row['state'] == 'IDLE' && used != null && now.difference(used) >= const Duration(days: 30);
  }
  Future<void> collectOne(Cancellation token) async {
    final account = await quark.workspaceAccount();
    if(account == null) return;
    final registry = await _registry(), root = registry['rootFid'];
    if (root is! String || root.isEmpty) return;
    final jobs = Map<String, dynamic>.from(registry['jobs'] ?? {});
    final selected = jobs.values.whereType<Map>().where((r) => collectable(r, DateTime.now()) && r['movieKey'] is String && registeredRoot(registry,r['movieKey'],r['rootFid'])).firstOrNull;
    if (selected == null) return;
    final jobRoot=selected['rootFid'] as String;
    final context = ShareFile(share: const ShareCandidate(shareId: 'owned', name: cloudFolder), id: jobRoot, parentId: jobRoot, name: '', size: 0, path: '/$cloudFolder/', accountOwned: true);
    final children = await quark.listOwned(context, token);
    if (!children.any((f) => f.id == selected['fid'] && f.parentId == jobRoot && f.directory && f.name == selected['name'])) return;
    token.check();
    final fid=selected['fid'],name=selected['name'];
    if(fid is! String || name is! String || fid==root || jobs[fid] != selected) return;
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
      if(await quark.workspaceAccount()!=account) return;
      final pendingRegistry=await _registry(),pendingJobs=Map<String,dynamic>.from(pendingRegistry['jobs']??{});
      final row=pendingJobs[fid];
      if(row is Map){row['state']='GC_DELETE_PENDING';row['deleteTaskId']=e.taskId;pendingRegistry['jobs']=pendingJobs;await storage.write(await _key(),pendingRegistry);}
      return;
    }
    if(await quark.workspaceAccount()!=account) return;
    if (selected['journalKey'] is String) await storage.write(selected['journalKey'], {});
    final latest=await _registry(),latestJobs=Map<String,dynamic>.from(latest['jobs']??{});
    latestJobs.remove(fid); latest['jobs']=latestJobs;await storage.write(await _key(),latest);
  }
}
