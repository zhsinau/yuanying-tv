import 'resource.dart';
import 'discovery_storage.dart';
import 'quark_resolver.dart';
import 'quark_workspace.dart';
import 'scope_creation.dart';
import 'serial_archive_attempts.dart';
import 'pansou.dart';

/// A post-publication best-effort operation. DELETE UNKNOWN is reconcile-only.
class SmartZipCleanup {
  final QuarkShareResolver quark;
  final ResourceDiscoveryStorage storage;
  SmartZipCleanup(this.quark, this.storage);
  static bool eligible(Map journal, Map job, ResourceProvenance p,
          String account, String content) =>
      journal['account'] == account &&
      journal['movieKey'] == content &&
      journal['recoveryState'] == 'OUTPUT_VERIFIED' &&
      journal['archiveFid'] == p.originalArchiveFid &&
      journal['shareId'] == p.shareId &&
      journal['savedFid'] == p.savedArchiveFid &&
      journal['generatedFid'] == p.generatedFid &&
      journal['saveTask'] == p.saveTaskId &&
      journal['unarchiveTask'] == p.unarchiveTaskId &&
      journal['scopeFid'] == p.scopeFid &&
      job['createdByLauncher'] == true &&
      job['movieKey'] == content &&
      job['fid'] == p.scopeFid &&
      p.savedArchiveFid != p.originalArchiveFid &&
      p.savedArchiveFid != p.generatedFid;
  Future<void> clean(ShareFile media, String account, String content,
          Cancellation token) =>
      SerialArchiveAttempts.withLocalMaintenance(() async {
        final p = media.provenance;
        if (!media.accountOwned || p == null) return;
        if (await quark.workspaceAccount() != account)
          throw const PlaybackFailure('AUTH_REQUIRED');
        final registry = await storage
                .readCritical('${QuarkWorkspace.registryKey}:$account') ??
            {};
        final job = (registry['jobs'] as Map?)?[p.scopeFid];
        if (job is! Map || job['journalKey'] is! String) return;
        final key = job['journalKey'] as String,
            journal = await storage.readCritical(key);
        if (journal == null || !eligible(journal, job, p, account, content))
          return;
        await ScopeCreation(quark, storage)
            .verifyRoot(registry, content, job['rootFid'], token);
        final cleanupKey = '$key:intermediate-cleanup',
            cleanup = await storage.readCritical(cleanupKey) ?? {};
        final children =
            await ScopeCreation(quark, storage).stableList(p.scopeFid, token);
        if (cleanup['intent'] == true) {
          if (!children.rows.any((r) => r['fid'] == p.savedArchiveFid)) {
            cleanup['state'] = 'REMOVED';
            await storage.write(cleanupKey, cleanup);
          }
          return; // A timed-out delete is never sent again, even if still visible.
        }
        if (!children.rows
            .any((r) => r['fid'] == p.generatedFid && r['dir'] == true)) return;
        await storage.write(cleanupKey, {
          'intent': true,
          'state': 'UNKNOWN',
          'account': account,
          'scope': p.scopeFid,
          'zip': p.savedArchiveFid,
          'media': media.id,
          'published': true
        });
        await quark.deletePreparedZip(media, account, token,
            receipt: (task) async {
          await storage.write(cleanupKey, {
            'intent': true,
            'state': 'SUBMITTED',
            'account': account,
            'scope': p.scopeFid,
            'zip': p.savedArchiveFid,
            'media': media.id,
            'task': task,
            'published': true
          });
        });
      });
}
