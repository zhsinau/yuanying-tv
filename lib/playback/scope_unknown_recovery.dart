import '../models/content_item.dart';
import 'discovery_storage.dart';
import 'quark_resolver.dart';
import 'quark_workspace.dart';
import 'resource.dart';

/// One durable ledger reservation is the commit point. Journal and guard are
/// projections of that reservation; a crash repairs them, never allocates again.
/// Caller holds SerialArchiveAttempts' app-wide execution lock.
class ScopeUnknownRecovery {
  final QuarkShareResolver quark;
  final ResourceDiscoveryStorage storage;
  ScopeUnknownRecovery(this.quark,this.storage);
  Future<Map<String,dynamic>> inspect(ContentItem target,ShareFile archive) async {
    if(!['tv','variety'].contains(target.contentType) || archive.directory || archive.accountOwned ||
        !archive.name.toLowerCase().endsWith('.zip'))
      throw const PlaybackFailure('ARCHIVE_SCOPE_RECOVERY_INELIGIBLE');
    final account=await quark.workspaceAccount();
    if(account==null)throw const PlaybackFailure('AUTH_REQUIRED');
    final key='serial-archive:v2:$account:${archive.share.shareId}:${archive.id}';
    final ledger=await storage.readCritical(key);
    final guard=await storage.readCritical('serial-archive:guard:v2:$account');
    final registry=await storage.readCritical('${QuarkWorkspace.registryKey}:$account');
    if(ledger==null || guard==null || registry==null || ledger['schema']!=2 ||
        ledger['attempts'] is! List || (ledger['attempts'] as List).isEmpty || registry['jobs'] is! Map ||
        registry['rootFid'] is! String || (registry['rootFid'] as String).isEmpty)
      throw const PlaybackFailure('ARCHIVE_ATTEMPT_RECORD_MISSING');
    if(ledger['account']!=account || ledger['movieKey']!=target.key ||
        ledger['shareId']!=archive.share.shareId || ledger['archiveFid']!=archive.id ||
        ledger['parentFid']!=archive.parentId)throw const PlaybackFailure('ARCHIVE_IDENTITY_CONFLICT');
    if(ledger['scopeRecovery']!=null)throw const PlaybackFailure('ARCHIVE_SCOPE_RECOVERY_USED');
    // No unresolved sibling attempt may hide behind the latest pointer.
    for(final p in (ledger['attempts'] as List).take((ledger['attempts'] as List).length-1)) {
      if(p is! Map || p['journal'] is! String)throw const PlaybackFailure('ARCHIVE_ATTEMPT_RECORD_MISSING');
      final prior=await storage.readCritical(p['journal']);
      if(prior==null || prior['account']!=account || prior['attemptId']!=p['id'] ||
          prior['shareId']!=archive.share.shareId || prior['archiveFid']!=archive.id ||
          prior['parentFid']!=archive.parentId || prior['movieKey']!=target.key ||
          (p['quarantined']!=true && prior['generatedFid']==null))
        throw const PlaybackFailure('ARCHIVE_SCOPE_RECOVERY_INELIGIBLE');
    }
    final pointer=(ledger['attempts'] as List).last;
    if(pointer is! Map || pointer['journal'] is! String || pointer['ownershipKey']!=pointer['journal'])
      throw const PlaybackFailure('ARCHIVE_ATTEMPT_RECORD_MISSING');
    final physical=pointer['journal'] as String,j=await storage.readCritical(physical);
    if(j==null || j['attemptId']!=pointer['id'] || j['attemptJournalKey']!=physical ||
        j['account']!=account || j['movieKey']!=target.key || j['shareId']!=archive.share.shareId ||
        j['archiveFid']!=archive.id || j['parentFid']!=archive.parentId)
      throw const PlaybackFailure('ARCHIVE_RECEIPT_CONFLICT');
    if(j['scopeCreateIntent']!=true || j['scopeFid']!=null ||
        j['saveSubmitted']==true || j['unarchiveSubmitted']==true ||
        ['saveTask','savedFid','unarchiveTask','generatedFid','saveState','unarchiveState'].any((f)=>j[f]!=null))
      throw const PlaybackFailure('ARCHIVE_SCOPE_RECOVERY_INELIGIBLE');
    for(final suffix in [':receipt:scope',':receipt:save',':receipt:unarchive',':active']) {
      if(await storage.readCritical('$physical$suffix')!=null)
        throw const PlaybackFailure('ARCHIVE_SCOPE_RECOVERY_INELIGIBLE');
    }
    if((registry['jobs'] as Map).values.whereType<Map>().any((r)=>r['journalKey']==physical))
      throw const PlaybackFailure('ARCHIVE_SCOPE_RECOVERY_INELIGIBLE');
    if(guard['pausedBy']!=key || guard['attemptId']!=pointer['id'] ||
        guard['state']!='UNKNOWN' || guard['allowIndependent']!=false)
      throw const PlaybackFailure('ARCHIVE_SCOPE_RECOVERY_GUARD_CONFLICT');
    final active=await storage.readCritical('archive-rescue:active');
    if(active?['key']==physical || active?['key']=='archive-rescue:v1:${archive.share.shareId}:${archive.id}')
      throw const PlaybackFailure('ARCHIVE_SCOPE_RECOVERY_INELIGIBLE');
    return {'key':key,'ledger':ledger,'guard':guard,'old':pointer};
  }

  Future<void> prepare(ContentItem target,ShareFile archive,{required bool confirmed}) async {
    final account=await quark.workspaceAccount();
    if(account==null)throw const PlaybackFailure('AUTH_REQUIRED');
    final key='serial-archive:v2:$account:${archive.share.shareId}:${archive.id}';
    var ledger=await storage.readCritical(key);
    if(ledger?['scopeRecovery']==null) {
      if(!confirmed)return;
      final evidence=await inspect(target,archive);
      ledger=Map<String,dynamic>.from(evidence['ledger']);
      final old=Map<String,dynamic>.from(evidence['old']);
      final id='${DateTime.now().microsecondsSinceEpoch}-scope';
      final physical='$key:attempt:$id';
      final seed={'attemptId':id,'attemptJournalKey':physical,'receiptKey':physical,
        'account':account,'shareId':archive.share.shareId,'archiveFid':archive.id,
        'parentFid':archive.parentId,'movieKey':target.key,'state':'PREPARED',
        'recoveryType':'SCOPE_UNKNOWN_ISOLATED_RECOVERY','recoveryOf':old['id']};
      ledger['scopeRecovery']={'used':true,'phase':'RECOVERY_INTENT_PERSISTED',
        'authorization':'USER_EXPLICIT',
        'authorizedAt':DateTime.now().toUtc().toIso8601String(),'oldAttemptId':old['id'],
        'oldJournal':old['journal'],'oldGuard':evidence['guard'],'newAttemptId':id,
        'newJournal':physical,'seed':seed};
      ledger['attempts']=[...(ledger['attempts'] as List),{'id':id,'journal':physical,
        'ownershipKey':physical,'recoveryType':'SCOPE_UNKNOWN_ISOLATED_RECOVERY'}];
      await storage.write(key,ledger); // Atomic reservation + old guard snapshot.
    }
    final r=ledger!['scopeRecovery'];
    if(r is! Map || r['used']!=true || r['seed'] is! Map || ledger['account']!=account ||
        ledger['movieKey']!=target.key || ledger['parentFid']!=archive.parentId ||
        ledger['shareId']!=archive.share.shareId || ledger['archiveFid']!=archive.id)
      throw const PlaybackFailure('ARCHIVE_RECEIPT_CONFLICT');
    final guardKey='serial-archive:guard:v2:$account';
    final guard=await storage.readCritical(guardKey);
    final newest=(ledger['attempts'] as List).last;
    if(newest is! Map || newest['id']!=r['newAttemptId'] || newest['journal']!=r['newJournal'] ||
        r['seed']['attemptId']!=r['newAttemptId'] || r['seed']['attemptJournalKey']!=r['newJournal'])
      throw const PlaybackFailure('ARCHIVE_RECEIPT_CONFLICT');
    final oldMatch=guard?['pausedBy']==key && guard?['attemptId']==r['oldAttemptId'] && guard?['state']=='UNKNOWN' && guard?['allowIndependent']==false;
    final newMatch=guard?['pausedBy']==key && guard?['attemptId']==r['newAttemptId'];
    final completed=await storage.readCritical(r['newJournal']);
    if(!oldMatch && !newMatch) {
      if(guard?['pausedBy']==null && completed?['generatedFid']!=null)return;
      throw const PlaybackFailure('ARCHIVE_SCOPE_RECOVERY_GUARD_CONFLICT');
    }
    final seed=Map<String,dynamic>.from(r['seed']);
    if(seed['account']!=account || seed['shareId']!=archive.share.shareId || seed['archiveFid']!=archive.id ||
        seed['parentFid']!=archive.parentId || seed['movieKey']!=target.key || seed['recoveryOf']!=r['oldAttemptId'] ||
        seed['recoveryType']!='SCOPE_UNKNOWN_ISOLATED_RECOVERY')
      throw const PlaybackFailure('ARCHIVE_RECEIPT_CONFLICT');
    if(completed==null)await storage.write(r['newJournal'],seed);
    else for(final f in ['attemptId','attemptJournalKey','account','shareId','archiveFid','parentFid','movieKey','recoveryOf','recoveryType']) {
      if(completed[f]!=seed[f])throw const PlaybackFailure('ARCHIVE_RECEIPT_CONFLICT');
    }
    if(oldMatch)await storage.write(guardKey,{...guard!, 'pausedBy':key,
      'attemptId':r['newAttemptId'],'state':'RECOVERY_RESERVED','allowIndependent':false,
      'transferFrom':r['oldAttemptId'],'recoveryType':'SCOPE_UNKNOWN_ISOLATED_RECOVERY'});
  }
}
