import '../app_identity.dart';
import 'dart:convert';
import 'discovery_storage.dart';
import 'pansou.dart';
import 'quark_resolver.dart';
import 'quark_workspace.dart';
import 'resource.dart';
import 'search_trace.dart';

/// Serial archive only. Neither this reader nor verify() mutates cloud/local
/// state. Generic movie scans and the existing GC reader are unchanged.
class ScopeListing {
  final List<Map<String, dynamic>> rows;
  final int pages;
  ScopeListing(this.rows, this.pages);
  Map<String, dynamic> get evidence => {'pages':pages,'count':rows.length,
    'complete':true,'termination':'SHORT_PAGE','parentEvidence':
      rows.every((r)=>r['pdir_fid']!=null)?'SERVER_EXPLICIT':'QUERY_MEMBERSHIP_ONLY'};
}

class ScopeCreation {
  final QuarkShareResolver quark;
  final ResourceDiscoveryStorage storage;
  ScopeCreation(this.quark,this.storage);
  static String receiptKey(String key)=>'$key:receipt:scope';
  static String verificationKey(String key)=>'$key:scope-verification';

  Future<ScopeListing> list(String parent, Cancellation token) async {
    final rows=<Map<String,dynamic>>[], seen=<String>{};
    for(var page=1;page<=4;page++) {
      token.check();
      Future<Map<String,dynamic>> read()=>quark.archiveApi('file/sort',token,params:{
        'pdir_fid':parent,'_page':'$page','_size':'50'});
      late final Map<String,dynamic> result;
      try {result=await read();} on PlaybackFailure catch(e) {
        // One unanswered read used to throw away a finished unpacking. Reading
        // changes nothing, so ask once more before giving up.
        if(e.kind!='TIMEOUT')rethrow;
        token.check();
        result=await read();
      }
      if((result['status']!=null && result['status']!=200) ||
          (result['code']!=null && result['code']!=0))
        throw const PlaybackFailure('ARCHIVE_SCOPE_LIST_INVALID');
      final data=result['data'];
      final rawList=data is Map?data['list']:null;
      final rawMetadata=result['metadata'];
      searchTrace('scopeListPage',{'parentFid':parent,'requestedPage':page,'requestedSize':50,
        'listPresent':rawList is List,'count':rawList is List?rawList.length:null,
        'metadata':rawMetadata is Map?{for(final f in ['_page','_size','_count','_total','total'])
          if(rawMetadata[f] is num || rawMetadata[f]==null)f:rawMetadata[f]}:null,
        'rows':rawList is List?[for(final r in rawList.take(50).whereType<Map>())
          {'fid':r['fid'],'parentFid':r['pdir_fid'],'directory':r['dir'],
            'name':r['file_name'],'createdAt':r['created_at'],'updatedAt':r['updated_at']}]:null});
      if(data is! Map || data['list'] is! List)
        throw const PlaybackFailure('ARCHIVE_SCOPE_LIST_INVALID');
      final batch=data['list'] as List;
      final metadata=result['metadata'];
      if(metadata!=null && metadata is! Map)
        throw const PlaybackFailure('ARCHIVE_SCOPE_LIST_INVALID');
      // _page/_size are observed Quark pagination fields. Do not interpret
      // _count (observed on preview) as a file/sort total. Unknown advertised
      // totals fail closed pending a real schema fixture, rather than guessing.
      if(metadata is Map) {
        if((metadata['_page']!=null && metadata['_page']!=page) ||
            (metadata['_size']!=null && metadata['_size']!=50) ||
            (metadata['_total']!=null && metadata['_total']!=0) || metadata['total']!=null ||
            (metadata['_count']!=null && metadata['_count']!=batch.length))
          throw const PlaybackFailure('ARCHIVE_SCOPE_LIST_INCOMPLETE');
      }
      if(batch.length>50)throw const PlaybackFailure('ARCHIVE_SCOPE_LIST_INCOMPLETE');
      for(final raw in batch) {
        if(raw is! Map || raw['fid'] is! String || (raw['fid'] as String).isEmpty || raw['dir'] is! bool)
          throw const PlaybackFailure('ARCHIVE_SCOPE_LIST_INVALID');
        final row=Map<String,dynamic>.from(raw), fid=row['fid'] as String;
        if(!seen.add(fid))throw const PlaybackFailure('ARCHIVE_SCOPE_DUPLICATE_FID');
        if(row['pdir_fid']!=null && row['pdir_fid']!=parent)
          throw const PlaybackFailure('ARCHIVE_SCOPE_PARENT_CONFLICT');
        // Retain raw absence. Never substitute parent as server evidence.
        rows.add({'fid':fid,'pdir_fid':row['pdir_fid'],'dir':row['dir'],
          'file_name':row['file_name'],'created_at':row['created_at'],'updated_at':row['updated_at']});
      }
      if(batch.length<50)return ScopeListing(rows,page);
    }
    throw const PlaybackFailure('ARCHIVE_SCOPE_LIST_INCOMPLETE');
  }

  static List<String> _ids(ScopeListing listing)=>listing.rows.map((r)=>r['fid'] as String).toList()..sort();
  /// Two consecutive identical reads. Right after the launcher itself created
  /// a folder, Quark lists it only after a short delay: callers checking that
  /// creation pass [settleReads] so a changed pair is read again (still two
  /// identical reads). Every other caller keeps the strict single pair.
  Future<ScopeListing> stableList(String parent,Cancellation token,
      {int settleReads=0,Duration settle=const Duration(milliseconds:800)}) async {
    var previous=await list(parent,token);
    for(var attempt=0;attempt<=settleReads;attempt++) {
      final next=await list(parent,token);
      if(jsonEncode(_ids(previous))==jsonEncode(_ids(next)))return next;
      searchTrace('scopeListSettling',{'parentFid':parent,'attempt':attempt+1});
      await Future<void>.delayed(settle);
      token.check();
      previous=next;
    }
    throw const PlaybackFailure('ARCHIVE_SCOPE_LIST_UNSTABLE');
  }

  Future<void> verifyRoot(Map registry,String content,String root,Cancellation token) async {
    final global=registry['rootFid'];
    if(!QuarkWorkspace.registeredRoot(registry,content,root))throw const PlaybackFailure('ARCHIVE_SCOPE_CONFLICT');
    final roots=await list('0',token);
    if(!roots.rows.any((r)=>r['fid']==global&&r['dir']==true&&r['file_name']==cloudFolder))throw const PlaybackFailure('ARCHIVE_SCOPE_CONFLICT');
    if(root!=global){final work=(registry['works'] as Map)[content] as Map;final children=await list(global,token);
      if(work['parent']!=global||!children.rows.any((r)=>r['fid']==root&&r['dir']==true&&r['file_name']==work['name']))throw const PlaybackFailure('ARCHIVE_SCOPE_CONFLICT');}
  }
  Future<Map<String,dynamic>> verify(Map journal,Map receipt,Cancellation token) async {
    if(receipt['state']!='RECEIPT_UNVERIFIED')throw const PlaybackFailure('ARCHIVE_RECEIPT_CONFLICT');
    if((receipt['responseStatus']!=null && receipt['responseStatus']!=200) ||
        (receipt['responseCode']!=null && receipt['responseCode']!=0))
      throw const PlaybackFailure('ARCHIVE_SCOPE_RESPONSE_INVALID');
    for(final field in ['attemptId','account','shareId','archiveFid','parentFid','movieKey',
        'attemptJournalKey','requestedRootFid','requestedJobName']) {
      if(journal[field]==null || receipt[field]!=journal[field])
        throw const PlaybackFailure('ARCHIVE_RECEIPT_CONFLICT');
    }
    if(await quark.workspaceAccount()!=journal['account'])
      throw const PlaybackFailure('ARCHIVE_RECEIPT_CONFLICT');
    final root=receipt['requestedRootFid'],fid=receipt['fid'];
    if(root is! String || fid is! String || fid.isEmpty || fid==root)
      throw const PlaybackFailure('ARCHIVE_SCOPE_CONFLICT');
    if(receipt['serverParent']!=null && receipt['serverParent']!=root)
      throw const PlaybackFailure('ARCHIVE_SCOPE_PARENT_CONFLICT');
    if(journal['beforeComplete']!=true || journal['beforeFids'] is! List ||
        (journal['beforeFids'] as List).contains(fid))
      throw const PlaybackFailure('ARCHIVE_SCOPE_CONFLICT');
    final registry=await storage.readCritical('${QuarkWorkspace.registryKey}:${journal['account']}')??{};
    if(!QuarkWorkspace.registeredRoot(registry,journal['movieKey'],root))throw const PlaybackFailure('ARCHIVE_SCOPE_CONFLICT');
    final existing=(registry['jobs'] as Map? ?? {})[fid];
    if(existing!=null && (existing is! Map || existing['journalKey']!=journal['attemptJournalKey'] ||
        existing['movieKey']!=journal['movieKey'] || existing['rootFid']!=root ||
        existing['fid']!=fid || existing['createdByLauncher']!=true))
      throw const PlaybackFailure('ARCHIVE_SCOPE_CONFLICT');
    ScopeListing? last;
    for(var attempt=0;attempt<3;attempt++) {
      token.check();
      await verifyRoot(registry,journal['movieKey'],root,token);
      last=await list(root,token);
      final matches=last.rows.where((r)=>r['fid']==fid).toList();
      if(matches.isNotEmpty) {
        final row=matches.single;
        if(row['dir']!=true)throw const PlaybackFailure('ARCHIVE_SCOPE_CONFLICT');
        return {'state':'VERIFIED','fid':fid,'rootFid':root,'name':row['file_name'],
          'verifiedAt':DateTime.now().toUtc().toIso8601String(),'readAttempts':attempt+1,
          'listing':last.evidence,'serverParent':row['pdir_fid'],
          'parentEvidence':row['pdir_fid']==null?'QUERY_MEMBERSHIP_ONLY':'SERVER_EXPLICIT'};
      }
    }
    throw const PlaybackFailure('ARCHIVE_SCOPE_UNCERTAIN');
  }

  /// Registration is local and allowed only after verify has returned proof.
  Future<String> recover(String key,Map<String,dynamic> journal,Cancellation token) async {
    final receipt=await storage.readCritical(receiptKey(key));
    if(receipt==null)throw const PlaybackFailure('ARCHIVE_SCOPE_EVIDENCE_MISSING');
    Map<String,dynamic> proof;
    try {proof=await verify(journal,receipt,token);}
    catch(e) {
      await storage.write(verificationKey(key),{'state':'UNVERIFIED',
        'failedAssertion':e is PlaybackFailure?e.kind:'READ_ERROR',
        'at':DateTime.now().toUtc().toIso8601String()});
      rethrow;
    }
    await storage.write(verificationKey(key),proof);
    final registryKey='${QuarkWorkspace.registryKey}:${journal['account']}';
    final registry=await storage.readCritical(registryKey)??{};
    if(!QuarkWorkspace.registeredRoot(registry,journal['movieKey'],proof['rootFid']))throw const PlaybackFailure('ARCHIVE_SCOPE_CONFLICT');
    final jobs=Map<String,dynamic>.from(registry['jobs']??{}), fid=proof['fid'] as String;
    final previous=jobs[fid];
    if(previous!=null && (previous is! Map || previous['journalKey']!=key))
      throw const PlaybackFailure('ARCHIVE_SCOPE_CONFLICT');
    jobs[fid]=previous??{'fid':fid,'rootFid':proof['rootFid'],'name':proof['name'],
      'movieKey':journal['movieKey'],'createdByLauncher':true,'journalKey':key,
      'state':'ACTIVE','lastUsed':DateTime.now().toUtc().toIso8601String()};
    registry['jobs']=jobs;
    if(registry['begun'] is Map)registry['begun']={...registry['begun'] as Map}..remove(journal['requestedJobName']);
    await storage.write(registryKey,registry);
    journal['scopeFid']=fid;journal['scopeValidation']='VERIFIED';
    await storage.write(key,journal);
    return fid;
  }

  /// The app was switched off while this folder was being created. Its name was
  /// made for this one attempt, so the drive itself tells whether it exists.
  Future<void> resumeInterrupted(String key,Map<String,dynamic> journal,Cancellation token) async {
    if(journal['scopeCreateIntent']!=true || journal['scopeFid']!=null ||
        await storage.readCritical(receiptKey(key))!=null)return;
    final root=journal['requestedRootFid'],name=journal['requestedJobName'];
    if(root is! String || name is! String || name.isEmpty)return;
    final found=(await stableList(root,token)).rows.where((r)=>r['dir']==true && r['file_name']==name).toList();
    if(found.length>1)return;
    if(found.isEmpty) {
      journal.remove('scopeCreateIntent');
      journal['scopeCreateState']='NOT_CREATED';
      return storage.write(key,journal);
    }
    await storage.write(receiptKey(key),{
      for(final field in ['attemptId','account','shareId','archiveFid','parentFid','movieKey',
          'attemptJournalKey','requestedRootFid','requestedJobName'])field:journal[field],
      'state':'RECEIPT_UNVERIFIED','fid':found.single['fid'],'serverParent':found.single['pdir_fid'],
      'receivedAt':DateTime.now().toUtc().toIso8601String()});
  }

  Future<String> create(String key,Map<String,dynamic> journal,Cancellation token) async {
    if(journal['scopeCreateIntent']==true)return recover(key,journal,token);
    final account=await quark.workspaceAccount();
    if(account==null || account!=journal['account'])throw const PlaybackFailure('AUTH_REQUIRED');
    final registry=await storage.readCritical('${QuarkWorkspace.registryKey}:$account')??{};
    var root=(registry['works'] as Map?)?[journal['movieKey']]?['fid'] ?? registry['rootFid'];
    // Never manufacture an unreceipted root in this serial-only protocol.
    final roots=await stableList('0',token);
    if(root==null) {
      final candidates=roots.rows.where((r)=>r['dir']==true && r['file_name']==cloudFolder).toList();
      if(candidates.length!=1)throw const PlaybackFailure('WORKSPACE_ROOT_MISSING');
      root=candidates.single['fid'];registry['rootFid']=root;
      await storage.write('${QuarkWorkspace.registryKey}:$account',registry);
    }
    if(root is! String || root.isEmpty)throw const PlaybackFailure('WORKSPACE_ROOT_MISSING');
    await verifyRoot(registry,journal['movieKey'],root,token);
    final before=await stableList(root,token);
    final name='job_${DateTime.now().microsecondsSinceEpoch}';
    journal.addAll({'requestedRootFid':root,'requestedJobName':name,'beforeComplete':true,
      'beforeFids':_ids(before),'beforeListing':before.evidence,'scopeCreateIntent':true,
      'scopeCreateState':'SEND_INTENT','scopeCreateIntentAt':DateTime.now().toUtc().toIso8601String()});
    await storage.write(key,journal);token.check();
    // For the cleanup, should this be cut off before the folder is registered.
    final latest=await storage.readCritical('${QuarkWorkspace.registryKey}:$account')??{};
    await storage.write('${QuarkWorkspace.registryKey}:$account',{...latest,'begun':{...?latest['begun'] as Map?,
      name:{'journalKey':key,'movieKey':journal['movieKey'],'rootFid':root,'at':DateTime.now().toUtc().toIso8601String()}}});
    final response=await quark.archiveApi('file',token,body:{'pdir_fid':'0','file_name':'','dir_path':root==registry['rootFid']?'/$cloudFolder/$name':'/$cloudFolder/${(registry['works'] as Map)[journal['movieKey']]['name']}/$name','dir_init_lock':false});
    final data=response['data'];
    // Persist even a malformed response, so intent is never interpreted as no
    // directory created. No registry/GC eligibility is conferred by this row.
    await storage.write(receiptKey(key),{
      for(final field in ['attemptId','account','shareId','archiveFid','parentFid','movieKey',
          'attemptJournalKey','requestedRootFid','requestedJobName'])field:journal[field],
      'state':'RECEIPT_UNVERIFIED','fid':data is Map?data['fid']:null,
      'serverParent':data is Map?data['pdir_fid']:null,
      'responseStatus':response['status'],'responseCode':response['code'],
      'receivedAt':DateTime.now().toUtc().toIso8601String()});
    // If receipt write throws, SEND_INTENT survives; no new create is allowed.
    return recover(key,journal,token);
  }
}
