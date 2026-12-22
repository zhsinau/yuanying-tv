import '../playback/serial_content_controller.dart';
import 'dart:async';
import 'package:flutter/material.dart';
import '../models/content_item.dart';
import '../playback/playback_controller.dart';
import '../playback/episode_binding.dart';
import '../playback/serial_video_save.dart';
import '../playback/serial_transfer_batch.dart';
import '../playback/serial_playback.dart';
import '../playback/serial_progress.dart';
import '../playback/resource.dart';
import '../playback/pansou.dart';
import 'serial_manual_rescue.dart';
import 'tv_tile.dart';

class SerialTransferPage extends StatefulWidget {
  final PlaybackController service;
  final ContentItem target;
  final EpisodeBindingStore store;
  final List<ShareFile> files;
  final bool autoUnzip;
  const SerialTransferPage(
      {super.key,
      required this.service,
      required this.target,
      required this.store,
      required this.files, this.autoUnzip = false});
  @override
  State<SerialTransferPage> createState() => _SerialTransferPageState();
}

class _SerialTransferPageState extends State<SerialTransferPage> {
  final selected = <String>{};
  final completed = <ShareFile>[];
  int? anchor;
  String? error;
  bool _opening = false, _starting = false;
  Cancellation? _playToken;
  SerialTransferBatch? get batch => widget
      .service.serialTransfers['${widget.store.profile}:${widget.target.key}'];
  bool get running => batch?.running == true;
  @override
  void initState() {
    super.initState();
    batch?.addListener(changed);
    if(widget.autoUnzip) {
      selected.addAll(widget.files.map((f)=>f.identity.id));
      WidgetsBinding.instance.addPostFrameCallback((_) { if(mounted) start(true); });
    }
  }

  void changed() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    _playToken?.cancel();
    batch?.removeListener(changed);
    super.dispose();
  }

  Future<void> start(bool unzip, {bool retryFailed = false}) async {
    if (running || _starting) return;
    _starting = true;
    try {
      final files = widget.files
          .where((f) =>
              selected.contains(f.identity.id) &&
              (unzip ? f.name.toLowerCase().endsWith('.zip') : f.isVideo))
          .toList();
      if (files.isEmpty) {
        setState(() => error = '请先选择对应的视频或ZIP文件');
        return;
      }
      final service = widget.service,
          target = widget.target,
          store = widget.store;
      final account = await service.quark.workspaceAccount();
      if (account == null) {
        if (mounted) setState(() => error = '请先登录夸克');
        return;
      }
      final key = '${store.profile}:${target.key}';
      batch?.removeListener(changed);
      late final SerialTransferBatch job;
      final allOutcomes = <SerialExtractionResult>[];
      final publishFiles = <ShareFile>[];
      final batchKey = 'serial-transfer-batch:v1:$account:$key';
      final previous = await service.discoveryStorage.readCritical(batchKey);
      if(previous!=null && (previous['account']!=account || previous['content']!=target.key)) throw const PlaybackFailure('ARCHIVE_IDENTITY_CONFLICT');
      final successes = <String>{
        for (final id in (previous?['successful'] as List? ?? []))
          if (id is String) id
      };
      final recordFiles = <String, ShareFile>{
        for (final row in previous?['selected'] as List? ?? [])
          if (row is Map)
            deserializeSerialFile(row,
                        const ShareCandidate(shareId: 'owned', name: '转存记录'))
                    .identity
                    .id:
                deserializeSerialFile(
                    row, const ShareCandidate(shareId: 'owned', name: '转存记录')),
        for (final file in files) file.identity.id: file
      };
      job = SerialTransferBatch(onOutcome: (file, state) async {
        if (state == 'COMPLETED' || state == 'RECOVERED') successes.add(file.identity.id);
        await service.discoveryStorage.write(batchKey, {
          'account': account,
          'content': target.key,
          'selected': recordFiles.values.map(serializeSerialFile).toList(),
          'successful': successes.toList(),
          'outcomes': Map<String,String>.from(job.outcomes),
          'attempts': Map<String,int>.from(job.attempts),
          'finished': job.finished
        });
      });
      job.outcomes.addAll(Map<String,String>.from(previous?['outcomes'] as Map? ?? {}));
      job.attempts.addAll(Map<String,int>.from(previous?['attempts'] as Map? ?? {}));
      if (retryFailed) {
        for (final file in files) {
          if (!successes.contains(file.identity.id)) job.attempts.remove(file.identity.id);
        }
      }
      service.serialTransfers[key] = job;
      job.addListener(changed);
      await service.discoveryStorage.write(batchKey, {
        'account': account,
        'content': target.key,
        'selected': recordFiles.values.map(serializeSerialFile).toList(),
        'successful': successes.toList(),
        'outcomes': Map<String,String>.from(job.outcomes),
        'attempts': Map<String,int>.from(job.attempts)
      });
      if (mounted) setState(() => error = null);
      unawaited(job.start(files, (file, segment) async {
        if (await service.quark.workspaceAccount() != account)
          throw const PlaybackFailure('AUTH_REQUIRED');
        // The per-file receipt restores known success without resubmitting; recheck cloud existence.
        if (unzip) {
          var outcomes =
              await extractSerialArchives(service, target, [file], job.token, safeBatch: true);
          allOutcomes.removeWhere((r) => r.archive.identity.id == file.identity.id);
          allOutcomes.addAll(outcomes);
          for (final r in outcomes) {
            publishFiles.addAll(r.videos);
            if (r.state == 'COMPLETED') successes.add(r.archive.identity.id);
          }
          final binding = extractionBinding(target, allOutcomes, account,
              batchArchives: files);
          if (binding != null) {
            final controller = _mergeTransfer(
                store, target, binding);
            await controller;
          }
          job.media..clear()..addAll({for(final f in publishFiles) f.identity.id:f}.values);
          if (outcomes
              .any((r) => r.state == 'UNCERTAIN' || r.state == 'UNPROCESSED'))
            throw PlaybackFailure(outcomes.firstWhere((r) => r.state == 'UNCERTAIN' || r.state == 'UNPROCESSED').failureKind ?? 'ARCHIVE_PENDING_REVIEW');
          if (outcomes.any((r) => r.state == 'RETRYABLE'))
            throw PlaybackFailure(outcomes.firstWhere((r) => r.state == 'RETRYABLE').failureKind ?? 'NETWORK_FAILED');
          if (outcomes.any((r) => r.state == 'FAILED'))
            throw const PlaybackFailure('ARCHIVE_TASK_FAILED');
          if (outcomes.isEmpty || outcomes.any((r) => r.state == 'RUNNING'))
            throw const PlaybackFailure('ARCHIVE_TASK_PENDING');
        } else {
          final owned =
              await SerialVideoSave(service.quark, service.discoveryStorage)
                  .save(target, file, job.token, safeBatch: true);
          publishFiles.add(owned);
          successes.add(file.identity.id);
          final binding = EpisodeSourceBinding(
              contentKey: target.key,
              kind: target.contentType,
              share: const ShareCandidate(
                  shareId: 'owned', name: '个人转存', source: 'save-only'),
              directoryFid:
                  'saved:${target.key}:${file.share.shareId}:${file.parentId}',
              directoryPath: '转存结果',
              extracted: true,
              accountScope: account,
              snapshot: [EpisodeSnapshotFile(owned)]);
          await _mergeTransfer(
              store, target, binding);
        }
        job.media
          ..clear()
          ..addAll({for(final f in publishFiles) f.identity.id:f}.values);
        if (mounted)
          setState(() {
            completed
              ..clear()
              ..addAll({for(final f in publishFiles) f.identity.id:f}.values);
          });
      }));
    } catch (e) {
      if (mounted)
        setState(
            () => error = e is PlaybackFailure ? e.message : '转存记录暂不可用，请重试');
    } finally {
      _starting = false;
    }
  }

  Future<void> play(ShareFile file) async {
    if (_opening) return;
    _opening = true;
    final t = Cancellation();
    _playToken = t;
    try {
      final media = await SerialPlaybackPreparation(
              widget.service.quark, widget.service.mediaReadiness)
          .prepare(file, t);
      await widget.service.play(media.file,
          preparedMedia: media,
          serialProgress: SerialProgressContext.forFile(
              profile: widget.store.profile,
              content: widget.target,
              file: media.file));
    } catch (e) {
      if (mounted)
        setState(() => error = e is PlaybackFailure ? e.message : '播放准备暂未完成');
    } finally {
      t.cancel();
      _opening = false;
      if (identical(_playToken, t)) _playToken = null;
    }
  }

  String status(ShareFile file) {
    final state = batch?.outcomes[file.identity.id];
    final count = batch?.attempts[file.identity.id] ?? 0;
    return switch(state) {
      null => '',
      'RUNNING' => '正在处理（第$count/3次）',
      'RECONCILE_WAIT' => '回执待核实，等待查询（第${count+1}/3次；不会重复提交）',
      'RETRY_WAIT' => '网络异常，等待重试（第${count+1}/3次）',
      'COMPLETED' => '已成功，可尝试播放',
      'RECOVERED' => '已恢复，可尝试播放',
      _ => '${count >= 3 ? '最终失败' : '未完成'}：${PlaybackFailure(state).message}（已尝试$count/3次）'
    };
  }
  Widget button(String text, VoidCallback click) => TvTile(
      onPressed: click,
      child: Padding(padding: const EdgeInsets.all(10), child: Text(text)));
  @override
  Widget build(BuildContext context) => Scaffold(
      body: SafeArea(
          child: Padding(
              padding: const EdgeInsets.all(20),
              child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Text('${widget.target.title} · 选择转存文件'),
                    Wrap(spacing: 8, children: [
                      if (!running && batch != null) button('重试所选失败项', () => start(widget.files.where((f)=>selected.contains(f.identity.id)).any((f)=>f.name.toLowerCase().endsWith('.zip')), retryFailed: true)),
                      button('返回', () => Navigator.pop(context)),
                      button('全选', () {
                        if (!running)
                          setState(() => selected
                              .addAll(widget.files.map((f) => f.identity.id)));
                      }),
                      button('取消全选', () {
                        if (!running) setState(() => selected.clear());
                      }),
                      if (running)
                        button('停止后续任务', () {
                          batch?.token.cancel();
                        }),
                      button('转存选中视频', () => start(false)),
                      button('转存并解压选中ZIP', () => start(true))
                    ]),
                    if(batch != null && !running) Text('成功${batch!.outcomes.values.where((s)=>s == 'COMPLETED' || s == 'RECOVERED').length}项 · 未完成${batch!.outcomes.values.where((s)=>s != 'COMPLETED' && s != 'RECOVERED').length}项；未完成项目可勾选后单独重试'),
                    Text(error ??
                        batch?.error ??
                        '已选${selected.length} · 已处理${batch?.finished ?? 0} · ${running ? '顺序处理中，播放时继续（应用进程存活期间）' : '选择区间起点后，在终点按“选到此处”'}'),
                    Expanded(
                        child: ListView(children: [
                      for (var i = 0; i < widget.files.length; i++)
                        Row(children: [
                          Expanded(
                              child: button(
                                  '${selected.contains(widget.files[i].identity.id) ? '✓ ' : ''}${widget.files[i].name} · ${status(widget.files[i])}',
                                  () {
                            if (!running)
                              setState(() {
                                final id = widget.files[i].identity.id;
                                if (!selected.add(id)) selected.remove(id);
                                anchor = i;
                              });
                          })),
                          button('选到此处', () {
                            if (!running)
                              setState(() {
                                final a = anchor ?? i;
                                for (var j = a < i ? a : i;
                                    j <= (a > i ? a : i);
                                    j++)
                                  selected.add(widget.files[j].identity.id);
                              });
                          })
                        ]),
                      for (final f in batch?.media ?? completed)
                        button('尝试播放 · ${f.name}', () => play(f)),
                    ])),
                  ]))));
}

/// Existing addExtracted owns migration, provenance union and progress identities.
Future<void> _mergeTransfer(EpisodeBindingStore store, ContentItem target, EpisodeSourceBinding incoming) async {
  final controller=SerialContentController(target,store,
    read:(_,__,___,____)async=>const SerialDirectoryListing([]),search:(_,__)async=>[]);
  try { await controller.addExtracted(incoming); } finally { controller.dispose(); }
}
