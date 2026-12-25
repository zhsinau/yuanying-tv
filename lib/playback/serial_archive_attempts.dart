import 'dart:convert';
import 'package:flutter/foundation.dart' show visibleForTesting;
import '../models/content_item.dart';
import 'archive_rescue.dart';
import 'discovery_storage.dart';
import 'pansou.dart';
import 'quark_resolver.dart';
import 'quark_workspace.dart';
import 'resource.dart';
import 'search_trace.dart';
import 'scope_creation.dart';
import 'scope_unknown_recovery.dart';

/// Only the explicitly user-triggered serial rescue uses this protocol.
/// Legacy journal and account-wide active evidence are never erased/mutated.
class SerialArchiveAttempts {
  final QuarkShareResolver quark;
  final ResourceDiscoveryStorage storage;
  static bool _busy = false;
  static bool _localMaintenance = false;
  static int _batches = 0;
  /// Attempts that sent something since the app started. A request of these that
  /// stayed without an answer is never sent again; one of an earlier run was cut
  /// off with the app (TV switched off), and nobody is waiting for it any more.
  static final Set<String> begunHere = {};
  @visibleForTesting
  static void restartForTest() => begunHere.clear();
  static void beginBatch() {
    if (_localMaintenance) throw const PlaybackFailure('ARCHIVE_BUSY');
    _batches++;
  }
  static void endBatch() { _batches--; }
  /// Fixed lock order: serial outer reservation, then engine reservation.
  static Future<T> withLocalMaintenance<T>(Future<T> Function() action) async {
    if (_busy || _batches != 0) throw const PlaybackFailure('ARCHIVE_BUSY');
    _busy = true;
    _localMaintenance = true;
    try { return await ArchiveRescue.withLocalMaintenance(action); }
    finally { _localMaintenance = false; _busy = false; }
  }
  SerialArchiveAttempts(this.quark, this.storage);
  static String sourceKey(String account, ShareFile f) =>
      'serial-archive:v2:$account:${f.share.shareId}:${f.id}';
  static bool unknown(Map j) =>
      (j['saveSubmitted'] == true && j['saveTask'] == null) ||
      (j['unarchiveSubmitted'] == true && j['unarchiveTask'] == null) ||
      (j['scopeCreateIntent'] == true && j['scopeFid'] == null);

  /// Detach an inactive item's account gate only after its durable identity is proven.
  /// Its journal remains authoritative; UNKNOWN is never permission to resubmit.
  static Future<void> isolatePrevious(ResourceDiscoveryStorage storage,
      String account, String currentKey) async {
    final guardKey = 'serial-archive:guard:v2:$account';
    final guard = await storage.readCritical(guardKey) ?? <String, dynamic>{};
    final previous = guard['pausedBy'];
    if (previous == null || previous == currentKey) return;
    if (previous is! String ||
        !(previous.startsWith('serial-archive:v2:$account:') || previous.startsWith('serial-video-save:v1:$account:')))
      throw const PlaybackFailure('ARCHIVE_ATTEMPT_RECORD_MISSING');
    final record = await storage.readCritical(previous);
    // Emptied (not missing): its saved file was deleted since, nothing is open.
    if (record != null && record.isEmpty) return storage.write(guardKey, <String,dynamic>{});
    if (record == null || record['account'] != account)
      throw const PlaybackFailure('ARCHIVE_ATTEMPT_RECORD_MISSING');
    Map journal = record;
    if (previous.startsWith('serial-archive:')) {
      final attempts = record['attempts'];
      if (attempts is! List || attempts.isEmpty || attempts.last is! Map)
        throw const PlaybackFailure('ARCHIVE_ATTEMPT_RECORD_MISSING');
      final entry = attempts.last as Map;
      final stored = await storage.readCritical(entry['journal']);
      if (stored != null && stored.isEmpty) return storage.write(guardKey, <String,dynamic>{});
      if (stored == null || stored['account'] != account || stored['archiveFid'] != record['archiveFid'] ||
          stored['parentFid'] != record['parentFid'] || stored['attemptId'] != entry['id'])
        throw const PlaybackFailure('ARCHIVE_IDENTITY_CONFLICT');
      journal = stored;
    }
    if (journal['scopeFid'] is String) {
      final registry = await storage.readCritical('${QuarkWorkspace.registryKey}:$account');
      final job = (registry?['jobs'] as Map?)?[journal['scopeFid']];
      if (job is! Map || job['createdByLauncher'] != true ||
          job['journalKey'] != journal['attemptJournalKey'] || job['movieKey'] != journal['movieKey'])
        throw const PlaybackFailure('ARCHIVE_SCOPE_CONFLICT');
    } else if (journal['scopeCreateIntent'] != true) {
      // Switched off between taking the gate and the first request: nothing was
      // sent, and it must not hold back every later save.
      if (!unknown(journal) && !const ['saveTask', 'savedFid', 'unarchiveTask'].any(journal.containsKey)) {
        return storage.write(guardKey, <String,dynamic>{});
      }
      throw const PlaybackFailure('ARCHIVE_SCOPE_EVIDENCE_MISSING');
    }
    await storage.write('$guardKey:held:$previous', {
      'account': account, 'sourceKey': previous, 'guard': Map<String,dynamic>.from(guard),
      'state': 'RECONCILE_ONLY', 'at': DateTime.now().toUtc().toIso8601String()
    });
    await storage.write(guardKey, <String,dynamic>{});
  }

  Future<List<ShareFile>> rescue(ContentItem target, ShareFile archive,
      Cancellation token, {required bool recoveryOnly,
      Future<void> Function()? beforeNewWrite, bool scopeRecoveryConfirmed=false, bool safeBatch=false}) async {
    if (_busy) throw const PlaybackFailure('ARCHIVE_BUSY');
    _busy = true;
    try {
      token.check();
      await ScopeUnknownRecovery(quark,storage).prepare(target,archive,confirmed:scopeRecoveryConfirmed);
      final account = await quark.workspaceAccount();
      if (account == null) throw const PlaybackFailure('AUTH_REQUIRED');
      final key = sourceKey(account, archive);
      final legacyKey = 'archive-rescue:v1:${archive.share.shareId}:${archive.id}';
      final guardKey = 'serial-archive:guard:v2:$account';
      final existingLedger = await storage.readCritical(key);
      if (existingLedger != null && (existingLedger['schema'] != 2 || existingLedger['attempts'] is! List))
        throw const PlaybackFailure('ARCHIVE_ATTEMPT_RECORD_MISSING');
      final ledger = existingLedger ?? <String, dynamic>{};
      if (safeBatch) await isolatePrevious(storage, account, key);
      final guard = await storage.readCritical(guardKey) ?? <String, dynamic>{};
      final registry = await storage.readCritical('${QuarkWorkspace.registryKey}:$account') ?? {};
      final legacyActive = await storage.readCritical('archive-rescue:active') ?? {};
      Future<void> releaseGuard() async {
        if (guard['pausedBy'] == key) {
          final remaining = Map<String, dynamic>.from(guard)..remove('pausedBy')..remove('attemptId')..remove('state');
          await storage.write(guardKey, remaining);
        }
      }
      if (ledger.isNotEmpty && (ledger['account'] != account ||
          ledger['shareId'] != archive.share.shareId || ledger['archiveFid'] != archive.id ||
          ledger['parentFid'] != archive.parentId || ledger['movieKey'] != target.key))
        throw const PlaybackFailure('ARCHIVE_IDENTITY_CONFLICT');
      ledger.addAll({'schema': 2, 'account': account, 'shareId': archive.share.shareId,
        'archiveFid': archive.id, 'parentFid': archive.parentId, 'movieKey': target.key});
      final attempts = List<dynamic>.from(ledger['attempts'] ?? []);
      // An emptied (not missing) journal: its result was deleted from the drive,
      // by the cleanup or by hand, and the archive may be unpacked again.
      while (attempts.isNotEmpty && attempts.last is Map &&
          (await storage.readCritical('${(attempts.last as Map)['journal']}'))?.isEmpty == true) {
        attempts.removeLast();
        ledger.remove('retryUsed');
        if (guard['pausedBy'] == key) {
          // That save was cut off while it held the gate, and is gone with it.
          await releaseGuard();
          guard..remove('pausedBy')..remove('attemptId')..remove('state');
        }
      }
      if (attempts.isEmpty) {
        if (guard['pausedBy'] == key ||
            (registry['jobs'] as Map? ?? {}).values.whereType<Map>().any((job) =>
              '${job['journalKey']}'.startsWith('$key:')))
          throw const PlaybackFailure('ARCHIVE_ATTEMPT_RECORD_MISSING');
        final old = await storage.readCritical(legacyKey);
        if ((old == null || old.isEmpty) &&
            (registry['jobs'] as Map? ?? {}).values.whereType<Map>().any((job) =>
              job['journalKey'] == legacyKey || '${job['journalKey']}'.startsWith('$key:')))
          throw const PlaybackFailure('ARCHIVE_ATTEMPT_RECORD_MISSING');
        if (old != null && old.isNotEmpty) {
          final job = (registry['jobs'] as Map?)?[old['scopeFid']];
          if (old['movieKey'] != target.key || job is! Map ||
              job['journalKey'] != legacyKey || job['fid'] != old['scopeFid'] ||
              job['movieKey'] != target.key || job['createdByLauncher'] != true)
            throw const PlaybackFailure('ARCHIVE_SCOPE_CONFLICT');
          final imported = '$key:legacy';
          // Persist the immutable source snapshot before its ledger pointer.
          await storage.write(imported, {...old, 'attemptId':'legacy',
            'attemptJournalKey':legacyKey, 'receiptKey':imported,
            'account':account, 'shareId':archive.share.shareId,'archiveFid':archive.id,
            'parentFid':archive.parentId});
          attempts.add({'id': 'legacy', 'journal': imported, 'ownershipKey': legacyKey,
            'quarantined':unknown(old)});
          ledger['attempts'] = attempts;
          await storage.write(key, ledger);
        }
      }
      /// Lets an attempt the app was switched off in the middle of go on, in the
      /// same folder of its own: at worst that folder holds one copy too many.
      Future<void> resumeInterrupted(Map attempt) async {
        final dataKey = attempt['journal'] as String;
        if (attempt['id'] == 'legacy' || attempt['quarantined'] == true || begunHere.contains(dataKey)) return;
        final journal = await storage.readCritical(dataKey);
        if (journal == null || !unknown(journal) || journal['account'] != account ||
            journal['attemptId'] != attempt['id'] || journal['recoveryType'] != null) return;
        await ScopeCreation(quark, _StrictStorage(storage)).resumeInterrupted(dataKey, journal, token);
        for (final stage in ['save', 'unarchive']) {
          if (journal['${stage}Submitted'] != true || journal['${stage}Task'] != null ||
              await storage.readCritical('$dataKey:receipt:$stage') != null) continue;
          journal['${stage}Submitted'] = false;
          journal['${stage}State'] = 'CUT_OFF_WITH_APP';
          await storage.write(dataKey, journal);
          searchTrace('archiveResumed', {'attemptId': attempt['id'], 'request': stage});
        }
      }
      Future<List<ShareFile>> run(Map attempt, bool readOnly) async {
        final dataKey = attempt['journal'] as String;
        if (!readOnly) begunHere.add(dataKey);
        final journal = await storage.readCritical(dataKey);
        if (journal == null || journal.isEmpty)
          throw const PlaybackFailure('ARCHIVE_ATTEMPT_RECORD_MISSING');
        if (journal['account'] != account || journal['attemptId'] != attempt['id'] ||
            journal['shareId'] != archive.share.shareId || journal['archiveFid'] != archive.id ||
            journal['parentFid'] != archive.parentId || journal['movieKey'] != target.key ||
            journal['attemptJournalKey'] != attempt['ownershipKey'])
          throw const PlaybackFailure('ARCHIVE_RECEIPT_CONFLICT');
        if (journal['scopeFid'] == null && journal['scopeCreateIntent'] == true) {
          final creationReceipt=await storage.readCritical(ScopeCreation.receiptKey(dataKey));
          if(creationReceipt!=null) {
            await ScopeCreation(quark,_StrictStorage(storage)).recover(dataKey,journal,token);
          } else {
          final matches = (registry['jobs'] as Map? ?? {}).values.whereType<Map>().where((job) =>
            job['journalKey'] == attempt['ownershipKey'] && job['movieKey'] == target.key &&
            job['createdByLauncher'] == true && job['rootFid'] == registry['rootFid']).toList();
          if (matches.length == 1 && matches.single['fid'] is String) {
            final root = registry['rootFid'];
            if (root is! String) throw const PlaybackFailure('ARCHIVE_SCOPE_CONFLICT');
            final children = await ScopeCreation(quark,_StrictStorage(storage)).list(root,token);
            final fid = matches.single['fid'];
            if (children.rows.any((f) => f['fid'] == fid && f['dir']==true)) {
              journal['scopeFid'] = fid;
              await storage.write(dataKey,journal);
            }
          }
          if (journal['scopeFid'] == null)
            throw const PlaybackFailure('ARCHIVE_SCOPE_EVIDENCE_MISSING');
          }
        }
        if (unknown(journal) && journal['scopeFid'] is String) {
          final scope = journal['scopeFid'] as String;
          final job = (registry['jobs'] as Map?)?[scope];
          if (job is! Map || job['fid'] != scope || job['createdByLauncher'] != true ||
              job['journalKey'] != attempt['ownershipKey'] || job['movieKey'] != target.key)
            throw const PlaybackFailure('ARCHIVE_SCOPE_CONFLICT');
          final rows = await quark.listOwned(ShareFile(share:archive.share,
            id:scope,parentId:scope,name:'',size:0,path:'/scope/',accountOwned:true),token);
          searchTrace('archiveUnknownScope',{'attemptId':attempt['id'],
            'archiveFid':archive.id,'scopeFid':scope,'children':[
              for(final row in rows) {'fid':row.id,'parentFid':row.parentId,'directory':row.directory}],
            'conclusion':'UNKNOWN_WITHOUT_RECEIPT'});
          // A same-name ZIP is not proof of the original save task's identity.
        }
        // Recover a legacy active receipt only after verifying the exact task's
        // scope, not merely a similarly named file or matching size.
        if (attempt['id'] == 'legacy' && legacyActive['key'] == legacyKey &&
            legacyActive['taskId'] is String) {
          final stage = legacyActive['stage'];
          if (['save', 'unarchive'].contains(stage) && journal['${stage}Task'] == null) {
            final id = legacyActive['taskId'];
            final response = await quark.archiveApi('task', token,
              params: {'task_id': id, 'retry_index': '0'});
            final data = response['data'];
            var valid = false;
            if (data is Map && data['task_id'] == id) {
              if (stage == 'save') {
                valid = (data['save_as'] as Map?)?['to_pdir_fid'] == journal['scopeFid'];
              } else {
                final result = data['unarchive_result'];
                valid = result is Map && result['origin_fid'] == journal['savedFid'] &&
                  journal['savedFid'] != null &&
                  (result['list'] as List? ?? []).any((r) =>
                    r is Map && r['pdir_fid'] == journal['scopeFid']);
              }
            }
            if (valid) {
              journal['${stage}Task'] = id;
              await storage.write(dataKey, journal);
            }
          }
        }
        final view = _AttemptStorage(storage, legacyKey, dataKey, '$dataKey:active',
          quarantineScope:attempt['quarantined']==true ? journal['scopeFid'] as String? : null);
        if (!readOnly) {
          if(journal['recoveryType']=='SCOPE_UNKNOWN_ISOLATED_RECOVERY') {
            await beforeNewWrite?.call();
            token.check();
          }
          if (guard['pausedBy'] != null && guard['pausedBy'] != key && guard['allowIndependent'] != true)
            throw const PlaybackFailure('ARCHIVE_BATCH_PAUSED');
          guard.addAll({'pausedBy':key,'attemptId':attempt['id'],
            'state':'IN_FLIGHT','allowIndependent':false});
          await storage.write(guardKey,guard);
        }
        try {
          return await ArchiveRescue(quark, view).rescue(target, archive, token,
            manualSelection: true, serialSelection: true, recoveryOnly: readOnly);
        } catch (e) {
          if (!recoveryOnly && e is PlaybackFailure && e.kind == 'ARCHIVE_SAVED_GONE' && journal['scopeFid'] is String) {
            // Its record is emptied, so the next attempt saves the archive again.
            await QuarkWorkspace(quark, storage).releaseGone(journal['scopeFid']);
            await storage.write(dataKey, {});
            await releaseGuard();
            rethrow;
          }
          if (!readOnly) {
            final latest = await storage.readCritical(dataKey);
            if (latest != null && unknown(latest)) {
              guard.addAll({'pausedBy':key,'attemptId':attempt['id'],'state':'UNKNOWN',
                'allowIndependent':latest['scopeCreateIntent']==true && latest['scopeFid']==null
                  ? false : journal['recoveryType']=='SCOPE_UNKNOWN_ISOLATED_RECOVERY' ? false : ledger['retryUsed'] == true});
              await storage.write(guardKey,guard);
              if (latest['scopeFid'] is String)
                await QuarkWorkspace(quark,_StrictStorage(storage)).touch(latest['scopeFid'],'QUARANTINED_UNKNOWN');
            } else if (latest != null &&
                (['REJECTED','CANCELLED_BEFORE_SEND'].contains(latest['saveState']) || ['REJECTED','CANCELLED_BEFORE_SEND'].contains(latest['unarchiveState']))) {
              await releaseGuard();
            }
          }
          rethrow;
        }
      }

      if (attempts.isNotEmpty) {
        final current = Map<String, dynamic>.from(attempts.last);
        if (safeBatch && !recoveryOnly) {
          final scope = (await storage.readCritical(current['journal']))?['scopeFid'];
          if (scope is String) await QuarkWorkspace(quark, _StrictStorage(storage)).renew(scope);
          await resumeInterrupted(current);
        }
        try {
          final files = await run(current, true);
          await releaseGuard();
          return files;
        } on PlaybackFailure catch (e) {
          if (recoveryOnly) rethrow;
          final journal = await storage.readCritical(current['journal']);
          if (journal == null) throw const PlaybackFailure('ARCHIVE_ATTEMPT_RECORD_MISSING');
          // Scope uncertainty is not save uncertainty: recover the same exact
          // receipt only. Legacy lost-fid cases never consume a save retry or
          // silently create another directory on a repeated user click.
          if(journal['scopeCreateIntent']==true && journal['scopeFid']==null)
            rethrow;
          if(unknown(journal) && journal['recoveryType']=='SCOPE_UNKNOWN_ISOLATED_RECOVERY')
            throw const PlaybackFailure('ARCHIVE_SCOPE_RECOVERY_USED');
          if (!unknown(journal)) {
            if (e.kind != 'ARCHIVE_NOT_PROCESSED') rethrow;
            // Receipt-known work resumes the SAME attempt (including preview,
            // polling and delayed visibility), never creates a replacement.
            try {
              final result = await run(current, false);
              await releaseGuard();
              return result;
            } catch (_) {
              // Reservation survives a crash/exception between submission and
              // its error handler. Other ZIPs cannot infer "nothing sent".
              rethrow;
            }
          }
          if (safeBatch) rethrow; // Automatic batches reconcile UNKNOWN, never create another attempt.
          if (ledger['retryUsed'] == true)
            throw const PlaybackFailure('ARCHIVE_RETRY_EXHAUSTED');
          if (!['ARCHIVE_SUBMISSION_UNCERTAIN', 'ARCHIVE_SCOPE_UNCERTAIN'].contains(e.kind)) rethrow;
          // Account gate pauses only new cloud operations; known output recovery
          // above remains independent. A different ZIP cannot bypass a NEW
          // uncertain submission. Historical legacy UNKNOWN is quarantined.
          if (guard['pausedBy'] != null && guard['pausedBy'] != key)
            throw const PlaybackFailure('ARCHIVE_BATCH_PAUSED');
          final scope = journal['scopeFid'];
          if (scope is String)
            await QuarkWorkspace(quark, _StrictStorage(storage)).touch(scope, 'QUARANTINED_UNKNOWN');
          ledger['retryUsed'] = true;
          current['quarantined'] = true;
          attempts[attempts.length - 1] = current;
        }
      } else {
        if (recoveryOnly) throw const PlaybackFailure('ARCHIVE_NOT_PROCESSED');
        if (guard['pausedBy'] != null && guard['allowIndependent'] != true)
          throw const PlaybackFailure('ARCHIVE_BATCH_PAUSED');
        // Unknown legacy writes are isolated only with verifiable registry
        // ownership. Corrupt/unowned global evidence must still fail closed.
        if (legacyActive['key'] != null && legacyActive['taskId'] == null) {
          final old = await storage.readCritical(legacyActive['key']);
          final job = (registry['jobs'] as Map?)?[old?['scopeFid']];
          if (old == null || job is! Map || job['createdByLauncher'] != true ||
              job['journalKey'] != legacyActive['key'] || job['fid'] != old['scopeFid'])
            throw const PlaybackFailure('ARCHIVE_PENDING_REVIEW');
          await QuarkWorkspace(quark, _StrictStorage(storage)).touch(job['fid'], 'QUARANTINED_UNKNOWN');
        } else if (legacyActive['key'] != null && legacyActive['key'] != legacyKey) {
          final response = await quark.archiveApi('task', token, params:{
            'task_id': legacyActive['taskId'], 'retry_index':'0'});
          final data = response['data'];
          if (data is! Map || data['task_id'] != legacyActive['taskId'] || data['status'] != 2)
            throw const PlaybackFailure('ARCHIVE_PENDING_REVIEW');
        }
      }
      token.check();
      await beforeNewWrite?.call(); // Existing per-file ZIP header proof.
      token.check();
      final id = '${DateTime.now().microsecondsSinceEpoch}-${attempts.length}';
      final dataKey = '$key:attempt:$id';
      final record = {'attemptId': id, 'attemptJournalKey': dataKey,
        'account': account, 'shareId': archive.share.shareId, 'archiveFid': archive.id,
        'parentFid': archive.parentId, 'movieKey': target.key, 'state': 'PREPARED'};
      await storage.write(dataKey, record);
      attempts.add({'id': id, 'journal': dataKey, 'ownershipKey': dataKey});
      ledger['attempts'] = attempts;
      await storage.write(key, ledger); // Reserve retry BEFORE any cloud write.
      // Crash-safe account reservation: never wait until an UNKNOWN exception
      // to write the gate. A quarantined retry may allow one independent ZIP;
      // that ZIP's new UNKNOWN then stops further new submissions.
      guard.addAll({'pausedBy':key,'attemptId':id,'state':'IN_FLIGHT','allowIndependent':false});
      await storage.write(guardKey, guard);
      try {
        final result = await run(Map<String, dynamic>.from(attempts.last), false);
        await releaseGuard();
        return result;
      } catch (_) {
        final latest = await storage.readCritical(dataKey);
        if (latest != null && unknown(latest)) {
          guard.addAll({'pausedBy': key, 'attemptId': id,
            'state': 'UNKNOWN', 'allowIndependent': latest['scopeCreateIntent']==true && latest['scopeFid']==null
              ? false : ledger['retryUsed'] == true,
            'at': DateTime.now().toUtc().toIso8601String()});
          await storage.write(guardKey, guard);
          if (latest['scopeFid'] is String)
            await QuarkWorkspace(quark, _StrictStorage(storage)).touch(latest['scopeFid'], 'QUARANTINED_UNKNOWN');
        } else if (latest != null &&
            (['REJECTED','CANCELLED_BEFORE_SEND'].contains(latest['saveState']) || ['REJECTED','CANCELLED_BEFORE_SEND'].contains(latest['unarchiveState']))) {
          await releaseGuard();
        }
        rethrow;
      }
    } finally { _busy = false; }
  }
}

class _StrictStorage extends ResourceDiscoveryStorage {
  final ResourceDiscoveryStorage delegate;
  _StrictStorage(this.delegate);
  @override Future<Map<String, dynamic>?> read(String key) => delegate.readCritical(key);
  @override Future<Map<String, dynamic>?> readCritical(String key) => delegate.readCritical(key);
  @override Future<void> write(String key, Map<String, dynamic> value) => delegate.write(key, value);
}
class _AttemptStorage extends _StrictStorage {
  final String logical, physical, active;
  final String? quarantineScope;
  _AttemptStorage(super.delegate, this.logical, this.physical, this.active,{this.quarantineScope});
  String mapKey(String key) => key == logical ? physical : key == 'archive-rescue:active' ? active : key;
  @override Future<Map<String, dynamic>?> read(String key) async {
    final row = await delegate.readCritical(mapKey(key));
    return row == null ? null : Map<String, dynamic>.from(jsonDecode(jsonEncode(row)));
  }
  @override Future<void> write(String key, Map<String, dynamic> value) {
    if(key.startsWith('${QuarkWorkspace.registryKey}:')) {
      for(final job in (value['jobs'] as Map? ?? {}).values.whereType<Map>()) {
        if(job['journalKey']==physical && job['state']=='IDLE' &&
            !RegExp(r'^job_[0-9]+$').hasMatch('${job['name']}'))
          job['state']='ISOLATED_NAME_VARIANT'; // Keep existing GC name guard.
      }
    }
    if(quarantineScope != null && key.startsWith('${QuarkWorkspace.registryKey}:')) {
      final job=(value['jobs'] as Map?)?[quarantineScope];
      if(job is Map) job['state']='QUARANTINED_UNKNOWN';
    }
    return delegate.write(mapKey(key), value);
  }
}
