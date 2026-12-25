import 'archive_rescue.dart';
import 'serial_archive_attempts.dart';
import 'scope_creation.dart';
import 'discovery_storage.dart';
import 'quark_resolver.dart';
import 'quark_workspace.dart';
import 'resource.dart';
import 'pansou.dart';
import '../models/content_item.dart';

/// Save-only reuses the scope receipt protocol; it never calls archive/unarchive.
class SerialVideoSave {
  final QuarkShareResolver quark;
  final ResourceDiscoveryStorage storage;
  SerialVideoSave(this.quark, this.storage);

  Future<ShareFile> save(
          ContentItem target, ShareFile source, Cancellation token, {bool safeBatch = false}) =>
      SerialArchiveAttempts.withLocalMaintenance(() async {
        token.check();
        if (!source.isVideo || source.accountOwned)
          throw const PlaybackFailure('UNSUPPORTED_MEDIA');
        final account = await quark.workspaceAccount();
        if (account == null) throw const PlaybackFailure('AUTH_REQUIRED');
        final key =
            'serial-video-save:v1:$account:${target.key}:${source.identity.id}';
        final guardKey = 'serial-archive:guard:v2:$account';
        if (safeBatch) await SerialArchiveAttempts.isolatePrevious(storage, account, key);
        final guard = await storage.readCritical(guardKey) ?? {};
        if (guard['pausedBy'] != null && guard['pausedBy'] != key)
          throw const PlaybackFailure('ARCHIVE_BATCH_PAUSED');
        final legacy =
            await storage.readCritical('archive-rescue:active') ?? {};
        if (legacy['key'] != null) throw const PlaybackFailure('ARCHIVE_BUSY');
        final journal = await storage.readCritical(key) ?? <String, dynamic>{};
        if (journal.isNotEmpty &&
            (journal['account'] != account ||
                journal['sourceIdentity'] != source.identity.id ||
                journal['movieKey'] != target.key ||
                journal['parentFid'] != source.parentId))
          throw const PlaybackFailure('ARCHIVE_IDENTITY_CONFLICT');
        journal.addAll({
          'account': account,
          'sourceIdentity': source.identity.id,
          'movieKey': target.key,
          'attemptId': 'save-only',
          'shareId': source.share.shareId,
          'archiveFid': source.id,
          'parentFid': source.parentId,
          'attemptJournalKey': key
        });
        await storage.write(key, journal);
        await storage.write(guardKey,
            {'pausedBy': key, 'state': 'IN_FLIGHT', 'allowIndependent': false});
        // See [SerialArchiveAttempts.begunHere].
        final cutOff = safeBatch && !SerialArchiveAttempts.begunHere.contains(key);
        SerialArchiveAttempts.begunHere.add(key);
        if (cutOff) await ScopeCreation(quark, storage).resumeInterrupted(key, journal, token);
        final scope = journal['scopeFid'] as String? ??
            await ScopeCreation(quark, storage).create(key, journal, token);
        if (await quark.workspaceAccount() != account)
          throw const PlaybackFailure('AUTH_REQUIRED');
        final registry = await storage
            .readCritical('${QuarkWorkspace.registryKey}:$account');
        final registered = (registry?['jobs'] as Map?)?[scope];
        if (registered is! Map ||
            registered['journalKey'] != key ||
            registered['movieKey'] != target.key ||
            registered['fid'] != scope ||
            !QuarkWorkspace.registeredRoot(registry??{},target.key,registered['rootFid']) ||
            registered['createdByLauncher'] != true)
          throw const PlaybackFailure('ARCHIVE_SCOPE_CONFLICT');
        if (cutOff) await QuarkWorkspace(quark, storage).renew(scope);
        if (journal['savedFid'] == null) {
          String? task = journal['saveTask'] as String?;
          if (task == null) {
            final receipt = await storage.readCritical('$key:receipt:save');
            // The receipt of an earlier save whose folder was deleted since.
            final old = receipt?['scopeFid'];
            final stale = old != scope && ((registry?['jobs'] as Map?)?[old] as Map?)?['journalKey'] != key;
            if (receipt != null && !stale) {
              if (receipt['account'] != account ||
                  receipt['scopeFid'] != scope ||
                  receipt['sourceIdentity'] != source.identity.id ||
                  receipt['taskId'] is! String)
                throw const PlaybackFailure('ARCHIVE_RECEIPT_CONFLICT');
              task = receipt['taskId'] as String;
              journal['saveTask'] = task;
              await storage.write(key, journal);
            }
          }
          if (task == null && cutOff && journal['saveSubmitted'] == true) {
            // Nothing else ever writes to this folder: the file is in it, or
            // the save never arrived.
            final there = (await quark.listOwned(
                ShareFile(share: source.share, id: scope, parentId: scope, name: '', size: 0, accountOwned: true),
                token)).where((f) => f.parentId == scope && f.isVideo && f.size == source.size).toList();
            if (there.length == 1) journal['savedFid'] = there.single.id;
            journal['saveSubmitted'] = false;
            await storage.write(key, journal);
          }
          if (task == null && journal['savedFid'] == null) {
            if (journal['saveSubmitted'] == true)
              throw const PlaybackFailure('ARCHIVE_SUBMISSION_UNCERTAIN');
            final access = await quark.archiveShareAccess(source, token);
            token.check();
            journal['saveSubmitted'] = true;
            await storage.write(key, journal);
            await storage.write(guardKey, {
              'pausedBy': key,
              'state': 'IN_FLIGHT',
              'allowIndependent': false
            });
            try { token.check(); } catch(_) {
              journal['saveSubmitted']=false;
              journal['saveState']='CANCELLED_BEFORE_SEND';
              await storage.write(key,journal);await storage.write(guardKey,{});
              rethrow;
            }
            try {
              final response =
                  await quark.archiveSubmission('share/sharepage/save', token, {
                'fid_list': [source.id],
                'fid_token_list': [access['fileToken']],
                'to_pdir_fid': scope,
                'pwd_id': source.share.shareId,
                'stoken': access['stoken'],
                'pdir_fid': source.parentId,
                'scene': 'link',
                'pdir_save_all': false
              });
              final data = response['data'];
              task = data is Map ? data['task_id'] as String? : null;
              if (task == null || task.isEmpty)
                throw const PlaybackFailure('ARCHIVE_TASK_MISSING');
              await storage.write('$key:receipt:save', {
                'account': account,
                'scopeFid': scope,
                'sourceIdentity': source.identity.id,
                'taskId': task
              });
              journal['saveTask'] = task;
              await storage.write(key, journal);
            } on PlaybackFailure catch (e) {
              if (e.kind == 'ARCHIVE_BUSINESS_REJECTED') {
                journal['saveSubmitted'] = false;
                await storage.write(key, journal);
                await storage.write(guardKey, {});
              }
              rethrow;
            }
          }
          if (task != null) {
          final data =
              await ArchiveRescue(quark, storage).waitKnownTask(task, token);
          final saved = data['save_as'];
          final ids = saved is Map ? saved['save_as_top_fids'] : null;
          if (saved is! Map ||
              saved['to_pdir_fid'] != scope ||
              ids is! List ||
              ids.length != 1 ||
              ids.single is! String)
            throw const PlaybackFailure('ARCHIVE_SAVE_AMBIGUOUS');
          journal['savedFid'] = ids.single;
          await storage.write(key, journal);
          }
        }
        final rows = await quark.listOwned(
            ShareFile(
                share: source.share,
                id: scope,
                parentId: scope,
                name: '',
                size: 0,
                accountOwned: true),
            token);
        if (await quark.workspaceAccount() != account)
          throw const PlaybackFailure('AUTH_REQUIRED');
        final owned = rows
            .where((f) =>
                f.id == journal['savedFid'] &&
                f.parentId == scope &&
                f.isVideo &&
                f.size == source.size)
            .firstOrNull;
        if (owned == null)
          throw const PlaybackFailure('ARCHIVE_OUTPUT_PENDING');
        await QuarkWorkspace(quark, storage).touch(scope, 'IDLE');
        await storage.write(guardKey, {});
        return ShareFile(
            share: owned.share,
            id: owned.id,
            parentId: owned.parentId,
            name: owned.name,
            size: owned.size,
            duration: owned.duration,
            path: owned.path,
            accountOwned: true,
            modified: owned.modified,
            provenance: ResourceProvenance(
                movieKey: target.key,
                movieYear: target.year,
                shareId: source.share.shareId,
                sourceTitle: source.share.name,
                movieParent: source.parentId,
                originalArchiveFid: '',
                savedArchiveFid: owned.id,
                saveTaskId: journal['saveTask'] as String? ?? '',
                unarchiveTaskId: '',
                scopeFid: scope,
                generatedFid: ''));
      });
}
