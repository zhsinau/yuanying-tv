import '../playback/short_request_recovery.dart';
import '../playback/serial_mp3_eligibility.dart';
import 'dart:convert';
import 'package:flutter/material.dart';
import '../models/content_item.dart';
import '../playback/playback_controller.dart';
import '../playback/serial_archive_attempts.dart';
import '../playback/manual_media_probe.dart';
import '../playback/serial_playback.dart';
import '../playback/resource.dart';
import '../playback/pansou.dart';
import '../playback/episode_binding.dart';
import '../playback/search_trace.dart';
import '../playback/serial_progress.dart';
import '../playback/manual_video_proof.dart';
export '../playback/manual_video_proof.dart';
import 'tv_tile.dart';

final _proofReadTrace=<String,String>{};
Future<bool> manualVideoKnown(PlaybackController service, ShareFile f) async {
  final d = await service.discoveryStorage.read(manualVideoKey(f));
  final matched=d!=null && !(f.accountOwned && d['schema']!=2) &&
      manualVideoProofMatches(d, f, loadedKey:manualVideoKey(f),
        accountScope:f.accountOwned ? await service.quark.workspaceAccount() : null);
  if(!f.isVideo && !f.directory) {
    final trace=<String,Object?>{'filename':f.name,'fileKey':searchShareKey(f.identity.id),
      'recordReadable':d!=null,'matched':matched,'storedModifiedPresent':d?['modified']!=null,
      'listedModifiedPresent':f.modified!=null,'sizeMatches':d?['size']==f.size,
      'nameMatches':d?['name']==f.name,'parentMatches':d?['parent']==f.parentId};
    final signature=jsonEncode(trace);
    if(_proofReadTrace[f.identity.id]!=signature) {
      if(_proofReadTrace.length>=128) _proofReadTrace.remove(_proofReadTrace.keys.first);
      _proofReadTrace[f.identity.id]=signature;searchTrace('manualVideoProofRead',trace);
    }
  }
  return matched;
}

// Permission to attempt a fresh video probe, never proof that a sibling is video.
String? manualFolderPermissionKey(
    ShareFile f, String profile, String content, String? account) {
  if (f.directory ||
      f.accountOwned ||
      !f.name.toLowerCase().endsWith('.mp3') ||
      profile.isEmpty ||
      content.isEmpty ||
      account == null ||
      account.isEmpty ||
      f.parentId.isEmpty) return null;
  return 'serial.manual-folder.v1:${jsonEncode([
        profile,
        content,
        account,
        f.share.checkKey,
        f.parentId
      ])}';
}

Future<bool> manualVideoAllowed(PlaybackController service, ShareFile f,
    {required String profile, required String content}) async {
  if (await manualVideoKnown(service, f)) return true;
  final key = manualFolderPermissionKey(
      f, profile, content, await service.quark.workspaceAccount());
  if (key == null) return false;
  final d = await service.discoveryStorage.readCritical(key);
  return d?['verifiedPlayback'] == true && d?['seedFile'] is String;
}

/// Reads scoped directory admission, never manufactures per-file video proof.
Future<Set<String>> loadDirectoryMp3Candidates(PlaybackController service,
    Iterable<ShareFile> input,{required String profile,required String content}) async {
  final files=input.toList();
  String? account;
  try {account=await service.quark.workspaceAccount();} catch(_) {return {};}
  final groups=<String,List<ShareFile>>{};
  for(final file in files.where(directoryMp3Shape)) {
    final key=manualFolderPermissionKey(file,profile,content,account);
    if(key!=null)groups.putIfAbsent(key,()=>[]).add(file);
  }
  final eligible=<String>{};
  for(final entry in groups.entries) {
    try {
      final row=await service.discoveryStorage.readCritical(entry.key);
      if(row==null || row['verifiedPlayback']!=true || row['seedFile'] is! String)continue;
      if(row['schema']!=null && (row['schema']!=2 || row['scope']!=entry.key))continue;
      if(row['schema']==null && row.keys.any((k)=>!['verifiedPlayback','seedFile'].contains(k)))continue;
      ShareFile? seed=files.where((f)=>f.identity.id==row['seedFile']).firstOrNull;
      if(seed==null && row['schema']==2 && row['seedMetadata'] is Map) {
        seed=deserializeSerialFile(row['seedMetadata'],entry.value.first.share);
      }
      final sample=entry.value.first;
      if(seed==null || !directoryMp3Shape(seed) || seed.identity.id!=row['seedFile'] ||
          seed.share.checkKey!=sample.share.checkKey || seed.parentId!=sample.parentId ||
          !await manualVideoKnown(service,seed))continue;
      eligible.addAll(entry.value.map(directoryMp3CandidateKey));
    } catch(_) {/* One unreadable directory does not invalidate other evidence. */}
  }
  try {if(account!=await service.quark.workspaceAccount())return {};} catch(_) {return {};}
  return eligible;
}

Future<void> revokeDirectoryMp3Candidates(PlaybackController service,ShareFile file,
    {required String profile,required String content}) async {
  final key=manualFolderPermissionKey(file,profile,content,await service.quark.workspaceAccount());
  if(key==null)return;
  await service.discoveryStorage.write(key,{'schema':2,'scope':key,'verifiedPlayback':false,'seedFile':''});
}

/// User initiated and extension independent, with fresh identity and video proof.
Future<void> manualVideoPlay(
    PlaybackController service, ShareFile selected, Cancellation token,
    {SerialProgressContext? serialProgress}) async {
  ShareFile current = selected;
  String? provedKind;
  final media = await service.mediaReadiness.prepare(service.quark, selected, token,
      manual: true, directory: (child) async {
    final listing = await service.quark.listSerialDirectory(selected.share,
        selected.parentId, selected.path.substring(0, selected.path.lastIndexOf('/') + 1), child);
    final found = listing.files.where((f) => f.id == selected.id).firstOrNull;
    if(found == null) throw const SerialPlaybackFailure('RESOURCE_GONE','文件暂不可用，请刷新目录');
    current = found;
    return found;
  }, beforeVerify: (candidate, child) async {
    if(!await manualVideoKnown(service, manualProofFile(current,candidate.file))) {
      final kind = await ManualMediaProbe.inspect(candidate, child);
      if(kind == 'ZIP') throw const SerialPlaybackFailure('REAL_ZIP','这是压缩包，请选择在线解压');
      provedKind = kind;
    }
  });
  final proofFile = manualProofFile(current, media.file);
  if(provedKind != null) await writeManualVideoProof(service.discoveryStorage,current,media.file,provedKind!,
      accountScope:media.file.accountOwned ? await service.quark.workspaceAccount() : null);
  token.check();
  searchTrace('manualVideoVerified',
      {'filename': current.name, 'fileIdentity': current.identity.id});
  final previous =
      serialProgress == null ? null : service.watch.getSerial(serialProgress);
  final account = await service.quark.workspaceAccount();
  final previousConfirmed=service.confirmedSerialPlayback;
  await service.play(media.file,
      preparedMedia: media, serialProgress: serialProgress);
  final receipt =
      serialProgress == null ? null : service.watch.getSerial(serialProgress);
  final confirmed=service.confirmedSerialPlayback;
  final matchedCompletion=confirmed!=null && !identical(confirmed,previousConfirmed) &&
      confirmed.contextKey==serialProgress?.key && confirmed.resourceId==media.file.identity.id;
  if (serialProgress!=null && (matchedCompletion || (receipt != null &&
      receipt.positionMs > 0 &&
      receipt.durationMs > 0 &&
      receipt.lastResourceId == media.file.identity.id &&
      receipt.playedAt != null &&
      (previous?.playedAt == null ||
          receipt.playedAt!.isAfter(previous!.playedAt!))))) {
    final key = manualFolderPermissionKey(media.file, serialProgress.profile,
        serialProgress.contentKey, account);
    if (key != null && account == await service.quark.workspaceAccount()) {
      await service.discoveryStorage.write(key, {
        'schema':2,'scope':key,
        'verifiedPlayback': true,
        'seedFile': media.file.identity.id,
        'seedMetadata':serializeSerialFile(proofFile),
      });
    }
  }
}

class SerialExtractionResult {
  final ShareFile archive;
  final List<ShareFile> videos;
  final String? error;
  final String state;
  final String? note;
  final String? failureKind;
  const SerialExtractionResult(this.archive, this.videos,
      [this.error, this.state = 'COMPLETED', this.note, this.failureKind]);
}

const serialArchiveBatchLimit = 24;
List<ShareFile> currentDirectoryZips(EpisodeSourceBinding binding) {
  if (!binding.complete)
    throw const SerialPlaybackFailure(
        'DIRECTORY_PARTIAL', '当前目录列表不完整，请刷新后再批量解压');
  final files = <String, ShareFile>{};
  for (final row in binding.snapshot) {
    final f = row.file;
    if (row.available &&
        !f.directory &&
        f.parentId == binding.directoryFid &&
        f.share.shareId == binding.share.shareId &&
        f.name.toLowerCase().endsWith('.zip')) files[f.identity.id] = f;
  }
  return files.values.toList();
}

/// Frozen current-directory snapshot. Serial jobs reuse separate workspace
/// scopes and durable engine journals; same filenames never deduplicate fids.
Future<List<SerialExtractionResult>> extractSerialArchives(
    PlaybackController service,
    ContentItem target,
    List<ShareFile> archives,
    Cancellation token,
    {void Function(int, int)? progress,
    bool recoveryOnly = false,
    bool safeBatch = false,
    bool scopeRecoveryConfirmed = false,
    Future<void> Function(List<SerialExtractionResult>)? onOutcome}) async {
  if (archives.length > serialArchiveBatchLimit) {
    final all=<SerialExtractionResult>[];
    for(var offset=0;offset<archives.length && !token.cancelled;offset+=serialArchiveBatchLimit) {
      final end=(offset+serialArchiveBatchLimit).clamp(0,archives.length);
      final previous=List<SerialExtractionResult>.of(all);
      final part=await extractSerialArchives(service,target,archives.sublist(offset,end),token,
        recoveryOnly:recoveryOnly,safeBatch:safeBatch,scopeRecoveryConfirmed:scopeRecoveryConfirmed,
        progress:(i,n)=>progress?.call(offset+i,archives.length),
        onOutcome:(rows)async {await onOutcome?.call([...previous,...rows]);});
      all.addAll(part);
      if(part.any((r)=>r.state=='UNPROCESSED'||r.state=='UNCERTAIN'))break;
    }
    return all;
  }
  SerialArchiveAttempts.beginBatch();
  try {
  final outcomes = <SerialExtractionResult>[];
  for (final archive in archives) {
    if (token.cancelled) break;
    progress?.call(outcomes.length + 1, archives.length);
    var precheckNetwork = false;
    try {
      searchTrace('serialArchiveStart', {
        'filename': archive.name,
        'fileIdentity': archive.identity.id,
        'index': outcomes.length + 1,
        'count': archives.length
      });
      final engine =
          SerialArchiveAttempts(service.quark, service.discoveryStorage);
      final files = await engine.rescue(target, archive, token,
          recoveryOnly: recoveryOnly, safeBatch: safeBatch,
          scopeRecoveryConfirmed: scopeRecoveryConfirmed,
          beforeNewWrite: () async {
        try {
        final media = await service.quark.resolveManualFile(archive, token);
        final kind = await service.mediaReadiness.container(media, token);
        if (kind != 'ZIP')
          throw const SerialPlaybackFailure(
              'ARCHIVE_IS_VIDEO', '文件实际是视频，请使用“尝试按视频播放”');
        } catch(e) { precheckNetwork = ShortRequestRecovery.network(e) || e is PlaybackFailure && e.kind == 'RESOLVE_FAILED'; rethrow; }
      });
      final videos = files
          .where((f) =>
              f.isVideo &&
              !RegExp(r'(?:^|[ ._\-/])(sample|trailer|interview|making[ ._-]*of)(?:$|[ ._\-/])|预告|花絮|采访',
                      caseSensitive: false)
                  .hasMatch(f.path))
          .toList();
      final account = await service.quark.workspaceAccount();
      final attempts = account == null
          ? null
          : await service.discoveryStorage
              .readCritical(SerialArchiveAttempts.sourceKey(account, archive));
      outcomes.add(SerialExtractionResult(
          archive,
          videos,
          videos.isEmpty ? '解压结果中没有可用视频候选' : null,
          videos.isEmpty ? 'FAILED' : 'COMPLETED',
          attempts?['retryUsed'] == true
              ? '使用独立隔离重试结果；旧未知任务仍保留，可能存在重复云端文件'
              : null));
      searchTrace('serialArchiveResult',
          {'filename': archive.name, 'videos': videos.length});
    } catch (e) {
      if (token.cancelled) break;
      final kind = precheckNetwork ? 'ARCHIVE_PRECHECK_NETWORK' : e is PlaybackFailure ? e.kind : ShortRequestRecovery.network(e) ? 'NETWORK_FAILED' : 'READ_ERROR';
      final journal = await service.discoveryStorage
          .read('archive-rescue:v1:${archive.share.shareId}:${archive.id}');
      final blockedUntouched = kind == 'ARCHIVE_PENDING_REVIEW' &&
          (journal == null || journal.isEmpty);
      final state = ['ARCHIVE_PRECHECK_NETWORK','NETWORK_FAILED','NETWORK_TIMEOUT'].contains(kind)
          ? 'RETRYABLE' : kind == 'ARCHIVE_NOT_PROCESSED' ||
              kind == 'ARCHIVE_BATCH_PAUSED' ||
              blockedUntouched
          ? 'UNPROCESSED'
          : kind == 'ARCHIVE_TASK_PENDING'
              ? 'RUNNING'
              : [
                  'ARCHIVE_PENDING_REVIEW',
                  'ARCHIVE_SUBMISSION_UNCERTAIN',
                  'ARCHIVE_OUTPUT_PENDING',
                  'ARCHIVE_RETRY_EXHAUSTED',
                  'ARCHIVE_SCOPE_UNCERTAIN',
                  'ARCHIVE_SCOPE_EVIDENCE_MISSING',
                  'ARCHIVE_SCOPE_RECOVERY_USED',
                  'TIMEOUT',
                  'RESOLVE_FAILED',
                  'READ_ERROR'
                ].contains(kind)
                  ? 'UNCERTAIN'
                  : 'FAILED';
      outcomes.add(SerialExtractionResult(
          archive,
          [],
          blockedUntouched
              ? '尚未处理，等待前项提交状态核实'
              : e is PlaybackFailure
                  ? '${e.message} (${e.kind})'
                  : '查询异常，状态待核实',
          state, null, kind));
      searchTrace('serialArchiveFailure', {
        'filename': archive.name,
        'kind': e is PlaybackFailure ? e.kind : e.runtimeType.toString()
      });
    }
    final account = await service.quark.workspaceAccount();
    await service.discoveryStorage.write(
        'serial-extract-progress:v1:$account:${target.key}:${archives.map((f) => f.identity.id).join('|')}',
        {
          'total': archives.length,
          'outcomes': [
            for (final r in outcomes)
              {
                'archive': serializeSerialFile(r.archive),
                'state': r.state,
                'error': r.error,
                'note': r.note,
                'videos': r.videos.map(serializeSerialFile).toList()
              }
          ],
        });
    await onOutcome?.call(List.unmodifiable(outcomes));
  }
  return outcomes;
  } finally { SerialArchiveAttempts.endBatch(); }
}

class SerialExtractionPage extends StatefulWidget {
  final ContentItem target;
  final String? profileId;
  final PlaybackController service;
  final List<SerialExtractionResult> outcomes;
  final Future<void> Function()? onConfirm;
  final ValueNotifier<List<SerialExtractionResult>>? liveOutcomes;
  final ValueNotifier<bool>? running;
  final int? total;
  const SerialExtractionPage(
      {super.key,
      required this.target,
      required this.service,
      required this.outcomes,
      this.profileId,
      this.onConfirm,
      this.liveOutcomes,
      this.running,
      this.total});
  @override
  State<SerialExtractionPage> createState() => _SerialExtractionPageState();
}

class _SerialExtractionPageState extends State<SerialExtractionPage> {
  final token = Cancellation();
  bool busy = false;
  String? error;
  List<SerialExtractionResult> get outcomes =>
      widget.liveOutcomes?.value ?? widget.outcomes;
  Future<void> play(ShareFile file) async {
    if (busy) return;
    setState(() {
      busy = true;
      error = null;
    });
    final release = widget.service.releases.beginForeground();
    try {
      final siblings = await widget.service.quark.listOwned(file, token);
      final fresh = siblings.where((f) => f.id == file.id).firstOrNull;
      if (fresh == null || !fresh.isVideo)
        throw const PlaybackFailure('LINK_BAD');
      final media = await widget.service.mediaReadiness.prepare(widget.service.quark, fresh, token);
      token.check();
      await widget.service.play(media.file,
          preparedMedia: media,
          serialProgress: widget.profileId == null
              ? null
              : SerialProgressContext.forFile(
                  profile: widget.profileId!,
                  content: widget.target,
                  file: media.file));
    } catch (e) {
      if (mounted && !token.cancelled)
        setState(() => error = e is PlaybackFailure ? e.message : '播放验证失败');
    } finally {
      release();
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
      listenable: Listenable.merge([
        if (widget.liveOutcomes != null) widget.liveOutcomes!,
        if (widget.running != null) widget.running!
      ]),
      builder: (_, __) => resultView(context));
  Widget resultView(BuildContext context) {
    final files = [for (final r in outcomes) ...r.videos];
    final binding = EpisodeSourceBinding(
        contentKey: widget.target.key,
        kind: widget.target.contentType,
        share: files.firstOrNull?.share ??
            outcomes.firstOrNull?.archive.share ??
            const ShareCandidate(shareId: 'owned', name: '解压结果'),
        directoryFid: 'extracted',
        directoryPath: '',
        confirmed: true,
        snapshot: files.map(EpisodeSnapshotFile.new).toList());
    final projection = EpisodeProjection.fromBinding(binding);
    final rows = [
      for (final unit in projection.units)
        for (final r in unit.resources) (unit.locator.label, r.file),
      for (final r in projection.raw) ('原始名称', r.file)
    ];
    final success = outcomes.where((r) => r.state == 'COMPLETED').length;
    final uncertain = outcomes.where((r) => r.state == 'UNCERTAIN').length;
    final failures = outcomes.where((r) => r.state == 'FAILED').length;
    final processing = outcomes.where((r) => r.state == 'RUNNING').length +
        (widget.running?.value == true ? 1 : 0);
    final remaining = (widget.total ?? outcomes.length) - outcomes.length;
    final untreated = outcomes.where((r) => r.state == 'UNPROCESSED').length;
    return Scaffold(
        backgroundColor: const Color(0xFF12151C),
        body: SafeArea(
            child: Padding(
                padding: const EdgeInsets.all(20),
                child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Row(children: [
                        Expanded(
                            child: Text('${widget.target.title} · 解压结果',
                                style: const TextStyle(fontSize: 24))),
                        if (widget.onConfirm != null && files.isNotEmpty)
                          TvTile(
                              key: const ValueKey('extract-confirm'),
                              onPressed: () async {
                                await widget.onConfirm!();
                                if (mounted)
                                  setState(() => error = '已确认节目身份 · 播放仍需逐文件验证');
                              },
                              child: const Padding(
                                  padding: EdgeInsets.all(10),
                                  child: Text('确认并设为当前片源'))),
                        TvTile(
                            key: const ValueKey('extract-return'),
                            autofocus: true,
                            onPressed: () => Navigator.pop(context),
                            child: const Padding(
                                padding: EdgeInsets.all(10),
                                child: Text('返回原始目录')))
                      ]),
                      Text(
                          error ??
                              (busy
                                  ? '正在严格验证并播放…'
                                  : '已完成$success · 处理中$processing · 待核实$uncertain · 失败$failures · 未处理$untreated · 剩余$remaining · 解压完成不等于播放验证通过'),
                          style: const TextStyle(color: Colors.amber)),
                      Expanded(
                          child: ListView(children: [
                        for (final (label, file) in rows)
                          TvTile(
                              key: ValueKey(
                                  '${file.provenance?.unarchiveTaskId}:${file.identity.id}'),
                              onPressed: () => play(file),
                              child: Padding(
                                  padding: const EdgeInsets.all(10),
                                  child: Text(
                                      '$label · ${file.name}\n${(file.size / 1e9).toStringAsFixed(1)} GB · 来源 ${outcomes.firstWhere((r) => r.videos.any((v) => v.identity.id == file.identity.id)).archive.name}'))),
                        for (final r in outcomes.where((r) => r.error != null))
                          Text('${r.archive.name}: ${r.error}', maxLines: 2),
                        for (final r in outcomes.where((r) => r.note != null))
                          Text('${r.archive.name}: ${r.note}',
                              style: const TextStyle(color: Colors.amber),
                              maxLines: 2)
                      ])),
                    ]))));
  }

  @override
  void dispose() {
    token.cancel();
    super.dispose();
  }
}

/// A result batch is a saved virtual candidate, not a cloud directory.
EpisodeSourceBinding? extractionBinding(
    ContentItem target, List<SerialExtractionResult> outcomes, String account,
    {List<ShareFile>? batchArchives}) {
  final files = <String, ShareFile>{};
  for (final r in outcomes) for (final f in r.videos) files[f.identity.id] = f;
  if (files.isEmpty) return null;
  final tasks = files.values
      .map((f) => f.provenance?.unarchiveTaskId ?? f.id)
      .toSet()
      .toList()
    ..sort();
  final binding = EpisodeSourceBinding(
      contentKey: target.key,
      kind: target.contentType,
      share: ShareCandidate(
          shareId: 'owned',
          name: '${target.title} · 解压结果',
          source: 'cloud-extract'),
      directoryFid: batchArchives == null
          ? tasks.join('_')
          : 'batch:${(batchArchives.map((a) => a.identity.id).toList()..sort()).join('|')}',
      directoryPath: '本次解压结果',
      extracted: true,
      accountScope: account,
      sourceArchives: batchArchives ??
          [
            for (final r in outcomes)
              if (r.videos.isNotEmpty) r.archive
          ],
      snapshot: files.values.map(EpisodeSnapshotFile.new).toList(),
      lastRefresh: DateTime.now());
  return unifyExtractedBindings([binding]).single;
}

final _extractionRefreshCursor=<String,int>{};
final _extractionRefreshFiles=<String,List<ShareFile>>{};
final _extractionRefreshSignature=<String,String>{};
Future<SerialDirectoryListing> refreshExtraction(
    PlaybackController service, EpisodeSourceBinding b, Cancellation t) async {
  if (await service.quark.workspaceAccount() != b.accountScope)
    throw const PlaybackFailure('AUTH_REQUIRED');
  final fresh = <ShareFile>[], parents = <String, ShareFile>{};
  for (final r in b.snapshot)
    parents.putIfAbsent(r.file.parentId, () => r.file);
  // Sequential groups retain the original per-request and account protections.
  final contexts=parents.values.toList()..sort((a,b)=>a.parentId.compareTo(b.parentId));
  final signature=contexts.map((f)=>f.parentId).join('|');
  if(_extractionRefreshSignature[b.identity]!=signature) {
    _extractionRefreshSignature[b.identity]=signature;
    _extractionRefreshCursor[b.identity]=0;_extractionRefreshFiles[b.identity]=[];
  }
  final start=(_extractionRefreshCursor[b.identity]??0).clamp(0,contexts.length);
  final end=(start+24).clamp(0,contexts.length);
  for (final context in contexts.sublist(start,end)) {
    t.check();
    final rows = await service.quark.listOwned(context, t);
    final wanted = b.snapshot
        .where((r) => r.file.parentId == context.parentId)
        .map((r) => r.file.identity.id)
        .toSet();
    fresh
        .addAll(rows.where((f) => f.isVideo && wanted.contains(f.identity.id)));
  }
  if(contexts.length>24) {
    final accumulated=_extractionRefreshFiles.putIfAbsent(b.identity,()=>[]);
    accumulated.addAll(fresh);
    if(end>=contexts.length) {
      final result=List<ShareFile>.of(accumulated);
      _extractionRefreshCursor.remove(b.identity);_extractionRefreshFiles.remove(b.identity);_extractionRefreshSignature.remove(b.identity);
      return SerialDirectoryListing(result);
    }
    _extractionRefreshCursor[b.identity]=end;
    return SerialDirectoryListing(fresh,complete:false);
  }
  return SerialDirectoryListing(fresh);
}
