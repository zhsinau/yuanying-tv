import 'candidate_display_policy.dart';
import 'quark_workspace.dart';
import 'dart:async';
import '../models/content_item.dart';
import 'context_qualification.dart';
import 'discovery_storage.dart';
import 'pansou.dart';
import 'quark_resolver.dart';
import 'release_semantics.dart';
import 'resource.dart';
import 'search_trace.dart';
import 'scope_creation.dart';
import 'archive_attempt_diagnostics.dart';

/// One app-wide rescue at a time (stricter than one per account). Submitted
/// tasks survive client cancellation. Journals prohibit blind resubmission.
class ArchiveRescue {
  static bool _busy = false;
  static bool _localMaintenance = false;
  static int _manualPreparations = 0;
  static bool beginManualPreparation() {
    if (_localMaintenance) return false;
    _manualPreparations++;
    return true;
  }
  static void endManualPreparation() { _manualPreparations--; }
  /// Same execution lock as rescue; never waits for an active operation.
  static Future<T> withLocalMaintenance<T>(Future<T> Function() action) async {
    if (_busy || _manualPreparations != 0) throw const PlaybackFailure('ARCHIVE_BUSY');
    _busy = true;
    _localMaintenance = true;
    try { return await action(); }
    finally { _localMaintenance = false; _busy = false; }
  }
  final QuarkShareResolver quark;
  final ResourceDiscoveryStorage storage;
  ArchiveRescue(this.quark, this.storage);
  /// Explicit user-requested scene audit: only known tasks and exact job fids.
  /// No save, unarchive, journal reset, ownership mutation or cleanup.
  Future<void> auditArchives(ContentItem target, List<ShareFile> archives,
      Cancellation token) async {
    await ArchiveAttemptDiagnostics(quark,storage).audit(target,archives,token);
    final account = await quark.workspaceAccount();
    if (account == null) throw const PlaybackFailure('AUTH_REQUIRED');
    final registry = await storage.readCritical('${QuarkWorkspace.registryKey}:$account') ?? {};
    final jobs = registry['jobs'] as Map? ?? {};
    final active = await storage.readCritical('archive-rescue:active');
    for (final archive in archives) {
      token.check();
      final key = 'archive-rescue:v1:${archive.share.shareId}:${archive.id}';
      final journal = await storage.readCritical(key) ?? {};
      final scope = journal['scopeFid'];
      final job = jobs[scope];
      searchTrace('archiveSceneJournal', {
        'movie': target.title, 'filename': archive.name, 'size': archive.size,
        'shareId': archive.share.shareId, 'archiveFid': archive.id,
        'parentFid': archive.parentId, 'path': archive.path,
        'scopeFid': scope, 'jobName': job is Map ? job['name'] : null,
        'movieKeyMatches': journal['movieKey'] == target.key,
        'saveTask': journal['saveTask'], 'savedFid': journal['savedFid'],
        'unarchiveTask': journal['unarchiveTask'], 'generatedFid': journal['generatedFid'],
        'saveSubmitted': journal['saveSubmitted'], 'unarchiveSubmitted': journal['unarchiveSubmitted'],
        'activeMatches': active?['key'] == key, 'activeStage': active?['stage'],
      });
      if (scope is! String || job is! Map || job['createdByLauncher'] != true ||
          job['journalKey'] != key || job['movieKey'] != target.key) continue;
      try {
        for (final stage in ['save', 'unarchive']) {
          final id = journal['${stage}Task'];
          if (id is! String || id.isEmpty) continue;
          final response = await quark.archiveApi('task', token, params: {'task_id': id, 'retry_index': '0'});
          final data = response['data'];
          searchTrace('archiveSceneTask', {'filename': archive.name, 'kind': stage,
            'taskId': id, 'identityMatches': data is Map && data['task_id'] == id,
            'status': data is Map ? data['status'] : null,
            'output': data is Map && data['unarchive_result'] is Map
              ? [for (final row in ((data['unarchive_result'] as Map)['list'] as List? ?? []).whereType<Map>())
                  {'fid': row['fid'], 'parentFid': row['pdir_fid'], 'directory': row['dir']}]
              : null});
        }
        final context = ShareFile(share: archive.share, id: scope, parentId: scope,
          name: '', size: 0, path: '/$scope/', accountOwned: true);
        final children = await quark.listOwned(context, token);
        for (final file in children) {
          searchTrace('archiveSceneOutput', {'filename': archive.name, 'scopeFid': scope,
            'fid': file.id, 'parentFid': file.parentId, 'name': file.name, 'directory': file.directory, 'size': file.size});
        }
      } catch (e) {
        if (token.cancelled) rethrow;
        searchTrace('archiveSceneReadError', {'filename': archive.name,
          'kind': e is PlaybackFailure ? e.kind : e.runtimeType.toString()});
      }
    }
  }
  /// Local, read-only diagnostics. Never clears intent or resubmits a task.
  Future<void> tracePendingStatus() async {
    final active = await storage.read('archive-rescue:active');
    final key = active?['key'];
    if (key is! String || key.isEmpty) return;
    final journal = await storage.read(key) ?? <String, dynamic>{};
    searchTrace('archivePendingStatus', {
      'stage': active?['stage'],
      'taskKnown': active?['taskId'] is String && (active!['taskId'] as String).isNotEmpty,
      'saveSubmitted': journal['saveSubmitted'] == true,
      'saveTaskKnown': journal['saveTask'] is String,
      'savedFileKnown': journal['savedFid'] is String,
      'unarchiveSubmitted': journal['unarchiveSubmitted'] == true,
      'unarchiveTaskKnown': journal['unarchiveTask'] is String,
      'generatedDirectoryKnown': journal['generatedFid'] is String,
      'scopeKnown': journal['scopeFid'] is String,
    });
  }
  static bool eligible(ContentItem movie, ShareFile f) {
    if (f.directory ||
        !RegExp(r'\.(zip|rar|7z)$', caseSensitive: false).hasMatch(f.name))
      return false;
    final parent = f.path.substring(0, f.path.lastIndexOf('/') + 1);
    final variants = ContextQualifier.titles(movie);
    final label =
        variants.any((t) => ContextQualifier.titleMatch(t, f.share.name));
    final local = variants.any((t) =>
        ContextQualifier.provenanceParentMatch(t, parent) ||
        ContextQualifier.titleMatch(t, f.name));
    final text = '${f.share.name}\n${f.path}';
    final ys = ContextQualifier.years(text)
      ..removeAll(
          ContextQualifier.years('${movie.title} ${movie.originalTitle}'));
    final ts = ContextQualifier.series('${movie.title} ${movie.originalTitle}'),
        cs = ContextQualifier.series(text);
    return label &&
        local &&
        (ys.isEmpty || ys.contains(int.tryParse(movie.year))) &&
        !(ts.isNotEmpty && cs.isNotEmpty && ts.intersection(cs).isEmpty) &&
        !ReleaseSemantics.collection(text) &&
        !ReleaseSemantics.episode(text) &&
        !ReleaseSemantics.otherMedia(movie, text) &&
        !ReleaseSemantics.capture(text) &&
        !ContextQualifier.extras.hasMatch(text);
  }

  Future<Map> waitKnownTask(String id, Cancellation token) => _task(id,token);
  Future<Map> _task(String id, Cancellation token,
      {String? expectedOrigin}) async {
    for (var i = 0; i < 20; i++) {
      token.check();
      final response = await quark.archiveApi('task', token,
          params: {'task_id': id, 'retry_index': '$i'});
      final data = response['data'];
      if (data is! Map || data['task_id'] != id)
        throw const PlaybackFailure('ARCHIVE_TASK_IDENTITY');
      final partial = data['unarchive_result'];
      if (expectedOrigin != null && partial is Map &&
          partial['origin_fid'] != null && partial['origin_fid'] != expectedOrigin)
        throw const PlaybackFailure('ARCHIVE_ORIGIN_CONFLICT');
      if (data['status'] == 2) {
        final active = await storage.read('archive-rescue:active');
        if (active?['taskId'] == id)
          await storage.write('archive-rescue:active', {});
        return data;
      }
      if (data['status'] != 0 && data['status'] != 1)
        throw const PlaybackFailure('ARCHIVE_TASK_FAILED');
      final due = Completer<void>();
      final timer = Timer(const Duration(milliseconds: 500), due.complete);
      void abort() {
        timer.cancel();
        if (!due.isCompleted) due.complete();
      }

      token.attach(abort);
      try {
        await due.future;
      } finally {
        token.detach(abort);
        timer.cancel();
      }
    }
    throw const PlaybackFailure('ARCHIVE_TASK_PENDING');
  }

  Future<List<ShareFile>> rescue(
      ContentItem movie, ShareFile archive, Cancellation token,
      {bool manualSelection = false, bool serialSelection = false,
      bool recoveryOnly = false}) async {
    token.check();
    if (serialSelection && (!manualSelection || !(['tv', 'variety'].contains(movie.contentType) || movie.contentType=='movie' && eligible(movie,archive))))
      throw const PlaybackFailure('ARCHIVE_IDENTITY_WEAK');
    if (!(manualSelection ? RecoverableArchivePolicy.admit(movie, archive) : eligible(movie, archive)))
      throw const PlaybackFailure('ARCHIVE_IDENTITY_WEAK');
    if (_busy) throw const PlaybackFailure('ARCHIVE_BUSY');
    _busy = true;
    final key = 'archive-rescue:v1:${archive.share.shareId}:${archive.id}';
    try {
      var journal = await storage.read(key) ?? <String, dynamic>{};
      final isolated = serialSelection && journal['attemptId'] is String;
      final physicalKey = isolated ? journal['attemptJournalKey'] as String : key;
      final receiptKey = isolated ? (journal['receiptKey'] as String? ?? physicalKey) : key;
      if (journal.isNotEmpty && journal['movieKey'] != movie.key)
        throw const PlaybackFailure('ARCHIVE_IDENTITY_CONFLICT');
      if (recoveryOnly && (!serialSelection || journal.isEmpty))
        throw const PlaybackFailure('ARCHIVE_NOT_PROCESSED');
      Future<void> writeAccess() async {
        final active = await storage.read('archive-rescue:active');
        if (active?['key'] != null && active!['key'] != key) {
          final task = active['taskId'];
          if (task is! String || task.isEmpty)
            throw const PlaybackFailure('ARCHIVE_PENDING_REVIEW');
          await _task(task, token);
        }
      }
      final active = await storage.read('archive-rescue:active');
      if (!serialSelection && active?['key'] != null && active!['key'] != key) {
        final task = active['taskId'];
        if (task is! String || task.isEmpty)
          throw const PlaybackFailure('ARCHIVE_PENDING_REVIEW');
        // A previous client may have stopped polling while the server continued.
        // Confirm its completion before allowing another account-side task.
        await _task(task, token);
      }
      Future<void> persist() => storage.write(key, journal);
      if (isolated) {
        for (final stage in ['save', 'unarchive']) {
          final receipt = await storage.read('$receiptKey:receipt:$stage');
          if (receipt == null) continue;
          if (receipt['attemptId'] != journal['attemptId'] ||
              receipt['account'] != journal['account'] ||
              receipt['scopeFid'] != journal['scopeFid'] ||
              receipt['archiveFid'] != archive.id ||
              receipt['shareId'] != archive.share.shareId ||
              receipt['inputFid'] != (stage == 'save' ? archive.id : journal['savedFid']) ||
              receipt['stage'] != stage || receipt['taskId'] is! String)
            throw const PlaybackFailure('ARCHIVE_RECEIPT_CONFLICT');
          if (journal['${stage}Task'] != null && journal['${stage}Task'] != receipt['taskId'])
            throw const PlaybackFailure('ARCHIVE_RECEIPT_CONFLICT');
          journal['${stage}Task'] = receipt['taskId'];
          await persist();
        }
      }
      Future<String> submit(
          String stage, String api, Map<String, dynamic> body) async {
        token.check();
        if (journal['${stage}Task'] is String) return journal['${stage}Task'];
        if (journal['${stage}Submitted'] == true)
          throw const PlaybackFailure('ARCHIVE_SUBMISSION_UNCERTAIN');
        if (recoveryOnly) throw const PlaybackFailure('ARCHIVE_NOT_PROCESSED');
        if (serialSelection) await writeAccess();
        if (isolated && await quark.workspaceAccount() != journal['account'])
          throw const PlaybackFailure('ARCHIVE_SCOPE_CONFLICT');
        journal['${stage}Submitted'] = true;
        if (isolated) {
          journal['${stage}State'] = 'SEND_INTENT';
          journal['${stage}IntentAt'] = DateTime.now().toUtc().toIso8601String();
          await persist();
        }
        await storage.write('archive-rescue:active',
            {'key': key, 'stage': stage, 'taskId': null});
        await persist(); // Durable intent precedes the write; uncertain != retry.
        try { token.check(); } catch (_) {
          if (isolated) {
            journal['${stage}Submitted'] = false;
            journal['${stage}State'] = 'CANCELLED_BEFORE_SEND';
            await persist();
          }
          rethrow;
        }
        late final Map<String, dynamic> response;
        try {
          response = isolated ? await quark.archiveSubmission(api, token, body)
            : await quark.archiveApi(api, token, body: body);
        } catch (e) {
          if (isolated) {
            final kind = e is PlaybackFailure ? e.kind : e.runtimeType.toString();
            journal['${stage}Error'] = kind;
            journal['${stage}State'] = kind == 'ARCHIVE_BUSINESS_REJECTED' ? 'REJECTED' : 'UNKNOWN';
            if (kind == 'ARCHIVE_BUSINESS_REJECTED') journal['${stage}Submitted'] = false;
            await persist();
          }
          rethrow;
        }
        final task = (response['data'] as Map?)?['task_id'];
        if (task is! String || task.isEmpty) {
          if (isolated) {
            journal['${stage}State'] = 'UNKNOWN';
            journal['${stage}Error'] = 'RECEIPT_PARSE';
            await persist();
          }
          throw const PlaybackFailure('ARCHIVE_TASK_MISSING');
        }
        if (isolated) {
          // A separately durable receipt can repair a later journal/index write.
          await storage.write('$receiptKey:receipt:$stage', {
            'attemptId': journal['attemptId'], 'account': journal['account'],
            'archiveFid': archive.id, 'shareId': archive.share.shareId,
            'scopeFid': journal['scopeFid'], 'stage': stage, 'taskId': task,
            'inputFid': stage == 'save' ? archive.id : journal['savedFid'],
            'receivedAt': DateTime.now().toUtc().toIso8601String(),
          });
          journal['${stage}State'] = 'RECEIPT';
        }
        journal['${stage}Task'] = task;
        if (isolated) await persist();
        await storage.write('archive-rescue:active',
            {'key': key, 'stage': stage, 'taskId': task});
        await persist();
        return task;
      }

      journal['movieKey'] = movie.key;
      if (journal['scopeFid'] == null) {
        if (recoveryOnly) throw const PlaybackFailure('ARCHIVE_NOT_PROCESSED');
        if (serialSelection) await writeAccess();
        token.check();
        final fid = isolated
          ? await ScopeCreation(quark,storage).create(physicalKey,journal,token)
          : await QuarkWorkspace(quark, storage).createJob(movie.key, token,
              journalKey: physicalKey);
        journal['scopeFid'] = fid;
        await persist();
      }
      final scope = '${journal['scopeFid']}';
      if (serialSelection) {
        final account = await quark.workspaceAccount();
        final registry = await storage.read('${QuarkWorkspace.registryKey}:$account');
        final job = (registry?['jobs'] as Map?)?[scope];
        if (account == null || job is! Map || job['createdByLauncher'] != true ||
            job['journalKey'] != physicalKey || job['movieKey'] != movie.key || job['fid'] != scope)
          throw const PlaybackFailure('ARCHIVE_SCOPE_CONFLICT');
      }
      await QuarkWorkspace(quark, storage).touch(scope, 'PENDING_SERVER_TASK');
      String saveTask;
      if (journal['saveTask'] is String)
        saveTask = journal['saveTask'];
      else {
        if (journal['saveSubmitted'] == true)
          throw const PlaybackFailure('ARCHIVE_SUBMISSION_UNCERTAIN');
        final access = await quark.archiveShareAccess(archive, token);
        saveTask = await submit('save', 'share/sharepage/save', {
          'fid_list': [archive.id],
          'fid_token_list': [access['fileToken']],
          'to_pdir_fid': scope,
          'pwd_id': archive.share.shareId,
          'stoken': access['stoken'],
          'pdir_fid': archive.parentId,
          'scene': 'link',
          'pdir_save_all': false
        });
      }
      final savedEarlier = journal['savedFid'] != null;
      if (journal['savedFid'] == null) {
        if (isolated) { journal['saveState'] = 'TASK_RUNNING'; await persist(); }
        final saved = await _task(saveTask, token);
        if (isolated) journal['saveState'] = 'TASK_COMPLETED';
        if ((saved['save_as'] as Map?)?['to_pdir_fid'] != scope)
          throw const PlaybackFailure('ARCHIVE_SAVE_SCOPE_CONFLICT');
        final ids = (saved['save_as'] as Map?)?['save_as_top_fids'];
        if (ids is! List || ids.length != 1 || ids.single is! String)
          throw const PlaybackFailure('ARCHIVE_SAVE_AMBIGUOUS');
        journal['savedFid'] = ids.single;
        if (serialSelection) journal['recoveryState'] = 'SAVED';
        await persist();
      }
      final savedFid = '${journal['savedFid']}';
      final scopeContext = ShareFile(
          share: archive.share,
          id: savedFid,
          parentId: scope,
          name: archive.name,
          size: archive.size,
          path: '/scope/${archive.name}',
          accountOwned: true);
      final before = await quark.listOwned(scopeContext, token);
      final cleanup=isolated?await storage.readCritical('$physicalKey:intermediate-cleanup'):null;
      final cleaned=cleanup?['intent']==true&&cleanup?['published']==true&&
        cleanup?['account']==journal['account']&&cleanup?['scope']==scope&&cleanup?['zip']==savedFid&&
        journal['recoveryState']=='OUTPUT_VERIFIED'&&journal['unarchiveTask'] is String&&journal['generatedFid'] is String;
      if (!cleaned && !before.any(
          (f) => f.id == savedFid && !f.directory &&
            (!isolated ? f.name == archive.name : f.parentId == scope))) {
        // Saved in an earlier run that was cut short, and deleted from the drive
        // since: with the folder empty there is nothing to go on from.
        if (isolated && savedEarlier && before.isEmpty)
          throw const PlaybackFailure('ARCHIVE_SAVED_GONE');
        throw const PlaybackFailure('ARCHIVE_SAVED_IDENTITY');
      }
      if (journal['unarchiveTask'] == null &&
          journal['unarchiveSubmitted'] != true) {
        // Quark preview is the concrete format/capability check, not ZIP-only.
        final preview =
            await quark.archiveApi('archive/preview_tree', token, body: {
          'fid': savedFid,
          'path_no': '0',
          'pwd': '',
          'remember_pwd': false,
          '_page': 1,
          '_size': 50
        });
        final data = preview['data'];
        if (data is! Map ||
            data['finish'] != true ||
            (data['total_file_count'] as num? ?? 0) <= 0 ||
            (data['total_file_count'] as num? ?? 0) > 200 ||
            (data['total_file_size'] as num? ?? 0) > 150000000000)
          throw const PlaybackFailure('ARCHIVE_PREVIEW_UNSUPPORTED');
        final names = (data['file_list'] as List? ?? [])
            .whereType<Map>()
            .map((r) => '${r['file_name'] ?? ''}')
            .join('\n');
        if ((!serialSelection && (ReleaseSemantics.collection(names) ||
            ReleaseSemantics.episode(names))) ||
            !RegExp(r'\.(mkv|mp4|m2ts|ts|avi|mov|webm)(?:$|\n)',
                    caseSensitive: false)
                .hasMatch(names))
          throw const PlaybackFailure('ARCHIVE_PREVIEW_AMBIGUOUS');
        journal['beforeFids'] = before.map((f) => f.id).toList();
        await persist();
      }
      final extractTask = await submit('unarchive', 'archive/unarchive', {
        'fid': savedFid,
        'to_pdir_fid': scope,
        'conflict_mode': 3,
        'suffix_type': 0,
        'pwd': '',
        'select_mode': 0
      });
      if (journal['generatedFid'] == null) {
        if (isolated) { journal['unarchiveState'] = 'TASK_RUNNING'; await persist(); }
        final task = await _task(extractTask, token, expectedOrigin: savedFid);
        if (isolated) journal['unarchiveState'] = 'TASK_COMPLETED';
        final result = task['unarchive_result'];
        // Quark may omit origin_fid in the completed result. The persisted
        // submission already binds this exact task to savedFid and scope;
        // a returned origin must agree, and generated ownership is checked below.
        if (result is! Map ||
            result['origin_fid'] != null && result['origin_fid'] != savedFid)
          throw const PlaybackFailure('ARCHIVE_ORIGIN_CONFLICT');
        final rows = (result['list'] as List? ?? []).whereType<Map>().toList();
        final generated = rows
            .where((r) =>
                r['dir'] == true &&
                r['pdir_fid'] == scope &&
                r['fid'] is String &&
                r['fid'] != savedFid)
            .toList();
        if (generated.length != 1)
          throw const PlaybackFailure('ARCHIVE_OUTPUT_AMBIGUOUS');
        journal['generatedFid'] = generated.single['fid'];
        journal['generatedName'] = generated.single['file_name'];
        if (serialSelection) journal['recoveryState'] = 'TASK_COMPLETED';
        await persist();
      }
      final generated = '${journal['generatedFid']}';
      var outputVisible = false;
      for (var attempt = 0; attempt < (serialSelection ? 3 : 1); attempt++) {
        final after = await quark.listOwned(scopeContext, token);
        outputVisible = after.any((f) => f.id == generated && (!serialSelection || f.parentId == scope) && f.directory);
        if (outputVisible) break;
        if (serialSelection && attempt < 2) {
          await Future<void>.delayed(const Duration(milliseconds: 500));
          token.check();
        }
      }
      if (!outputVisible) {
        if (serialSelection) { journal['recoveryState'] = 'OUTPUT_PENDING_VISIBILITY'; await persist(); }
        throw PlaybackFailure(serialSelection ? 'ARCHIVE_OUTPUT_PENDING' : 'ARCHIVE_OUTPUT_MISSING');
      }
      if (serialSelection) { journal['recoveryState'] = 'OUTPUT_VISIBLE'; await persist(); }
      final provenance = ResourceProvenance(
          movieKey: movie.key,
          movieYear: movie.year,
          shareId: archive.share.shareId,
          sourceTitle: archive.share.name,
          movieParent:
              archive.path.substring(0, archive.path.lastIndexOf('/') + 1),
          originalArchiveFid: archive.id,
          savedArchiveFid: savedFid,
          saveTaskId: saveTask,
          unarchiveTaskId: extractTask,
          scopeFid: scope,
          generatedFid: generated);
      final queue = <(String, String, List<String>, int)>[
        (generated, '/${journal['generatedName'] ?? ''}', [generated], 0)
      ];
      final files = <ShareFile>[];
      for (var requests = 0; queue.isNotEmpty && requests < 5; requests++) {
        token.check();
        final (fid, path, ancestors, depth) = queue.removeAt(0);
        final context = ShareFile(
            share: archive.share,
            id: fid,
            parentId: fid,
            name: '',
            size: 0,
            path: '$path/',
            accountOwned: true,
            provenance: provenance,
            ancestorFids: ancestors);
        final children = await quark.listOwned(context, token);
        files.addAll(children);
        for (final f in children.where((f) => f.directory)) {
          if (depth < 3)
            queue.add((f.id, f.path, [...ancestors, f.id], depth + 1));
        }
        if (files.length > 200)
          throw const PlaybackFailure('ARCHIVE_TRAVERSAL_BUDGET');
      }
      if (queue.isNotEmpty)
        throw const PlaybackFailure('ARCHIVE_TRAVERSAL_INCOMPLETE');
      searchTrace('archiveRescueMetadata', {
        'movie': movie.title,
        'files': files.length,
        'formatEvidence': archive.name.toLowerCase().endsWith('.zip')
            ? 'ZIP_E2E_VERIFIED'
            : 'FORMAT_UNVERIFIED'
      });
      await QuarkWorkspace(quark, storage).touch(scope, 'IDLE');
      if (serialSelection) {
        journal['recoveryState'] = 'OUTPUT_VERIFIED';
        await persist();
      }
      return files;
    } finally {
      _busy = false;
    }
  }
}
