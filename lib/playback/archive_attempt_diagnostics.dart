import '../models/content_item.dart';
import 'discovery_storage.dart';
import 'pansou.dart';
import 'quark_resolver.dart';
import 'quark_workspace.dart';
import 'scope_creation.dart';
import 'search_trace.dart';
import 'resource.dart';
import 'scope_unknown_recovery.dart';

/// Observational only: never calls rescue, migration, touch or storage.write.
class ArchiveAttemptDiagnostics {
  final QuarkShareResolver quark;
  final ResourceDiscoveryStorage storage;
  ArchiveAttemptDiagnostics(this.quark,this.storage);
  Future<void> audit(ContentItem target,List<ShareFile> archives,Cancellation token) async {
    final account=await quark.workspaceAccount();
    if(account==null)throw const PlaybackFailure('AUTH_REQUIRED');
    final registry=await storage.readCritical('${QuarkWorkspace.registryKey}:$account')??{};
    final guard=await storage.readCritical('serial-archive:guard:v2:$account')??{};
    final root=registry['rootFid'];
    final safeKey=(String? value)=>value?.replaceAll(account,'<account>');
    searchTrace('archiveAccountGuard',{'accountNamespace':account.substring(0,account.length<12?account.length:12),
      'rootFid':root,'holder':safeKey(guard['pausedBy'] as String?),
      'attemptId':guard['attemptId'],'state':guard['state'],
      'allowIndependent':guard['allowIndependent'],'at':guard['at']});
    if(root is String) {
      try {
        final listing=await ScopeCreation(quark,storage).list(root,token);
        searchTrace('archiveWorkspaceListing',{'rootFid':root,...listing.evidence});
        for(final row in listing.rows) {
          searchTrace('archiveWorkspaceDirectory',{'rootFid':root,...row,
            'parentEvidence':row['pdir_fid']==null?'QUERY_MEMBERSHIP_ONLY':'SERVER_EXPLICIT',
            'registered':(registry['jobs'] as Map? ?? {}).containsKey(row['fid'])});
        }
      } catch(e) {
        if(token.cancelled)rethrow;
        searchTrace('archiveWorkspaceReadError',{'kind':e is PlaybackFailure?e.kind:'READ_ERROR'});
      }
    }
    for(final archive in archives.take(24)) {
      token.check();
      final key='serial-archive:v2:$account:${archive.share.shareId}:${archive.id}';
      try {
        final ledger=await storage.readCritical(key);
        if(ledger==null) {
          searchTrace('archiveAttemptDiagnostic',{'filename':archive.name,'ledger':'NO_NEW_LEDGER',
            'shareId':archive.share.shareId,'archiveFid':archive.id});continue;
        }
        if(ledger['schema']!=2 || ledger['account']!=account || ledger['shareId']!=archive.share.shareId ||
            ledger['archiveFid']!=archive.id || ledger['parentFid']!=archive.parentId ||
            ledger['movieKey']!=target.key || ledger['attempts'] is! List)
          throw const PlaybackFailure('ARCHIVE_IDENTITY_CONFLICT');
        searchTrace('archiveScopeRecoveryBudget',{'filename':archive.name,
          'used':ledger['scopeRecovery']!=null,'reservation':ledger['scopeRecovery'] is Map ? {
            for(final f in ['phase','authorizedAt','oldAttemptId','newAttemptId'])f:ledger['scopeRecovery'][f]}:null});
        try {
          await ScopeUnknownRecovery(quark,storage).inspect(target,archive);
          searchTrace('archiveScopeRecoveryEligibility',{'filename':archive.name,'eligible':true});
        } catch(e) {
          searchTrace('archiveScopeRecoveryEligibility',{'filename':archive.name,'eligible':false,
            'reason':e is PlaybackFailure?e.kind:'CRITICAL_READ_ERROR'});
        }
        for(final raw in (ledger['attempts'] as List).take(3)) {
          if(raw is! Map || raw['journal'] is! String || raw['ownershipKey'] is! String)
            throw const PlaybackFailure('ARCHIVE_ATTEMPT_RECORD_MISSING');
          final keyPhysical=raw['journal'] as String;
          final j=await storage.readCritical(keyPhysical);
          if(j==null || j['attemptId']!=raw['id'] || j['account']!=account ||
              j['attemptJournalKey']!=raw['ownershipKey'] || j['archiveFid']!=archive.id ||
              j['shareId']!=archive.share.shareId || j['parentFid']!=archive.parentId || j['movieKey']!=target.key)
            throw const PlaybackFailure('ARCHIVE_RECEIPT_CONFLICT');
          final creation=await storage.readCritical(ScopeCreation.receiptKey(keyPhysical));
          final validation=await storage.readCritical(ScopeCreation.verificationKey(keyPhysical));
          final scope=j['scopeFid'];
          final job=(registry['jobs'] as Map? ?? {})[scope];
          final owned=job is Map && job['fid']==scope && job['rootFid']==root &&
            job['createdByLauncher']==true && job['movieKey']==target.key && job['journalKey']==raw['ownershipKey'];
          Map<String,dynamic>? safeCreation;
          if(creation!=null) safeCreation={for(final f in ['attemptId','requestedRootFid','requestedJobName',
            'fid','serverParent','state','receivedAt','responseStatus','responseCode'])f:creation[f]};
          searchTrace('archiveAttemptDiagnostic',{'movieKey':target.key,'filename':archive.name,
            'shareId':archive.share.shareId,'archiveFid':archive.id,'parentFid':archive.parentId,
            'attemptId':raw['id'],'legacy':raw['id']=='legacy','retryUsed':ledger['retryUsed'],
            'quarantined':raw['quarantined'],'requestedRootFid':j['requestedRootFid'],
            'requestedJobName':j['requestedJobName'],'scopeCreateIntent':j['scopeCreateIntent'],
            'scopeCreateState':j['scopeCreateState'],'scopeCreateIntentAt':j['scopeCreateIntentAt'],
            'creationReceipt':safeCreation,'scopeValidation':validation,
            'historicalEvidenceInsufficient':j['scopeCreateIntent']==true && scope==null && creation==null,
            'scopeFid':scope,'registryMatches':owned,'registryState':job is Map?job['state']:null,
            'beforeListing':j['beforeListing'],'saveSubmitted':j['saveSubmitted'],
            'saveState':j['saveState'],'saveTask':j['saveTask'],'savedFid':j['savedFid'],
            'unarchiveSubmitted':j['unarchiveSubmitted'],'unarchiveState':j['unarchiveState'],
            'unarchiveTask':j['unarchiveTask'],'generatedFid':j['generatedFid'],
            'guardMatches':guard['pausedBy']==key && guard['attemptId']==raw['id'],
            'saveError':j['saveError'],'unarchiveError':j['unarchiveError']});
          for(final stage in ['save','unarchive']) {
            final r=await storage.readCritical('$keyPhysical:receipt:$stage');
            searchTrace('archiveAttemptReceipt',{'filename':archive.name,'attemptId':raw['id'],'stage':stage,
              'receiptPresent':r!=null,'taskId':r?['taskId'],'scopeFid':r?['scopeFid'],
              'inputFid':r?['inputFid'],'receivedAt':r?['receivedAt']});
            final id=j['${stage}Task'];
            if(id is! String || !owned)continue;
            final response=await quark.archiveApi('task',token,params:{'task_id':id,'retry_index':'0'});
            final data=response['data'];
            searchTrace('archiveAttemptTask',{'filename':archive.name,'attemptId':raw['id'],'stage':stage,
              'taskId':id,'identityMatches':data is Map && data['task_id']==id,
              'status':data is Map?data['status']:null,
              'output':data is Map && data['unarchive_result'] is Map?
                [for(final row in ((data['unarchive_result'] as Map)['list'] as List? ?? []).whereType<Map>())
                  {'fid':row['fid'],'parentFid':row['pdir_fid'],'directory':row['dir']}]:null});
          }
        }
      } catch(e) {
        if(token.cancelled)rethrow;
        searchTrace('archiveAttemptReadError',{'filename':archive.name,
          'kind':e is PlaybackFailure?e.kind:'CRITICAL_READ_ERROR'});
      }
    }
  }
}
