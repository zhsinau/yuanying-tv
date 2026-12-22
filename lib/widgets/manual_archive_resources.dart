import '../playback/local_range_proxy.dart';
import 'dart:async';
import 'package:flutter/material.dart';
import '../models/content_item.dart';
import '../playback/archive_rescue.dart';
import '../playback/candidate_display_policy.dart';
import '../playback/candidate_qualification.dart';
import '../playback/context_qualification.dart';
import '../playback/playback_controller.dart';
import '../playback/pansou.dart';
import '../playback/resource.dart';
import 'tv_tile.dart';
import 'archive_task_report_dialog.dart';
import '../playback/archive_manual_unblock.dart';
import 'app_card_keys.dart';
import 'package:flutter/services.dart';

// A dialog must not treat the opening press's repeats as another activation.
// Scoped shortcut only: no global keyboard handler or background state.
class _ArchiveRepeatActivator extends ShortcutActivator {
  const _ArchiveRepeatActivator();
  @override String debugDescribeKeys() => 'Archive activation repeats';
  @override Iterable<LogicalKeyboardKey> get triggers => AppCardKeys.validationKeys;
  @override bool accepts(KeyEvent event, HardwareKeyboard state) =>
      event is KeyRepeatEvent && AppCardKeys.validationKeys.contains(event.logicalKey);
}
Widget _archivePressBoundary(Widget child) => Shortcuts(
    shortcuts: const {_ArchiveRepeatActivator(): DoNothingAndStopPropagationIntent()},
    child: child);

/// Menu only. Cloud work still requires the existing archive consent dialog.
Future<bool> showArchiveActionMenu(BuildContext context) async => await showDialog<bool>(
  context:context,builder:(ctx)=>_archivePressBoundary(AlertDialog(title:const Text('压缩包操作'),
    content:const Text('转存并解压后，仍需选择并验证实际视频。'),
    actions:[TextButton(autofocus:true,onPressed:()=>Navigator.pop(ctx,false),child:const Text('返回')),
      TextButton(onPressed:()=>Navigator.pop(ctx,true),child:const Text('转存并解压'))]))) ?? false;

/// Explicit manual rescue. Never publishes to a MovieSession or selects default.
Future<void> showManualArchive(BuildContext context, PlaybackController service,
    ContentItem target, ShareFile archive, {Future<void> Function(ShareFile,ResolvedMedia)? playFile}) async {
  if (!RecoverableArchivePolicy.admit(target, archive)) return;
  final consent = await showDialog<bool>(context: context, builder: (ctx) =>
      _archivePressBoundary(AlertDialog(title: const Text('疑似资源 · 需云解压'),
        content: Text('${archive.name}\n${archive.path}\n将保存到你的夸克并在线解压。压缩包尚不可播放，解压后还需选择、验证真实视频。'),
        actions: [TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('返回')),
          if(archiveTaskDiagnostics) TextButton(onPressed:()=>showArchiveTaskReport(ctx,
            directory:service.discoveryStorage.directory,
            unblock:ArchiveManualUnblock(directory:service.discoveryStorage.directory,
              account:service.quark.workspaceAccount,eligible:()=>service.canManuallyUnblockArchive),
            requestedKey:'archive-rescue:v1:${archive.share.shareId}:${archive.id}',requestedWork:target.key),
            child:const Text('读取本地任务状态（临时）')),
          TextButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('在线解压'))])));
  if (consent != true || !context.mounted) return;
  final token = Cancellation();
  final timer = Timer(const Duration(seconds: 45), token.cancel);
  final release = service.releases.beginForeground();
  List<ShareFile> files = [];
  String? error;
  bool busy = true;
  try {
    await showDialog<void>(context: context, builder: (ctx) => StatefulBuilder(
        builder: (ctx, update) {
      if (busy && files.isEmpty && error == null) {
        // One submission per dialog, started only after explicit consent.
        error = '';
        unawaited(() async {
          final preparation = ArchiveRescue.beginManualPreparation();
          try {
            if (!preparation) throw const PlaybackFailure('ARCHIVE_BUSY');
            await ContextQualifier.load();
            files = await ArchiveRescue(service.quark, service.discoveryStorage)
                .rescue(target, archive, token, manualSelection: true);
            token.check();
            files = files.where((f) {
              final q = ContextQualifier.qualify(target, f, files);
              return f.isVideo && !MovieCandidateDisplayPolicy.hardConflict(target, f, q) &&
                  CandidateQualification.physicalMain(f, files) >= 70;
            }).toList();
            error = files.isEmpty ? '解压完成，未确认可用正片；未启动播放' : null;
          } catch (e) {
            error = e is PlaybackFailure ? e.message : '云解压失败，请稍后重试';
          } finally {
            if (preparation) ArchiveRescue.endManualPreparation();
            timer.cancel();
            busy = false;
            if (ctx.mounted && !token.cancelled) update(() {});
          }
        }());
      }
      return Dialog(child: SizedBox(width: 680, height: 420, child: Column(children: [
        const Padding(padding: EdgeInsets.all(12), child: Text('解压结果 · 选择后验证播放')),
        if (busy) const Text('正在云解压…'),
        if (error != null && error!.isNotEmpty) Text(error!, style: const TextStyle(color: Colors.amber)),
        if(archiveTaskDiagnostics && !busy && error!=null && error!.isNotEmpty)
          TextButton(onPressed:()=>showArchiveTaskReport(ctx,
            directory:service.discoveryStorage.directory,
            unblock:ArchiveManualUnblock(directory:service.discoveryStorage.directory,
              account:service.quark.workspaceAccount,eligible:()=>service.canManuallyUnblockArchive),
            requestedKey:'archive-rescue:v1:${archive.share.shareId}:${archive.id}',requestedWork:target.key),
            child:const Text('读取本地任务状态（临时）')),
        Expanded(child: ListView(children: [for (final f in files)
          TvTile(onPressed: () async {
            if (busy) return;
            update(() { busy = true; error = null; });
            try {
              final media = await service.mediaReadiness.prepare(service.quark, f, token);
              token.check();
              if (!ctx.mounted) return;
              if(playFile!=null){await playFile(f,media);}else{await service.play(f, preparedMedia: media);}
              if (ctx.mounted) Navigator.pop(ctx);
            } catch (e) {
              if (ctx.mounted && !token.cancelled) update(() {
                busy = false;
                error = e is PlaybackFailure ? e.message : '媒体验证失败，未播放';
              });
            }
          }, child: Padding(padding: const EdgeInsets.all(10), child: Text(
              '${f.name}\n${(f.size / 1e9).toStringAsFixed(1)} GB · ${f.path}')))
        ])),
        TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('返回')),
      ])));
    }));
  } finally {
    timer.cancel();
    token.cancel();
    release();
  }
}
