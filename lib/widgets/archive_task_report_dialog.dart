import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart';
import 'package:path_provider/path_provider.dart';
import '../playback/archive_task_snapshot.dart';
import 'tv_tile.dart';
import '../playback/archive_manual_unblock.dart';
import 'package:flutter/services.dart';
import 'app_card_keys.dart';

const archiveTaskDiagnostics = bool.fromEnvironment('ARCHIVE_TASK_DIAGNOSTICS');

Future<void> showArchiveTaskReport(BuildContext context, {
    required Future<Directory> Function() directory,
    required String requestedKey, required String requestedWork, ArchiveManualUnblock? unblock}) =>
  showDialog<void>(context:context,barrierDismissible:false,builder:(_)=>ArchiveTaskReportDialog(
    reader:ArchiveTaskSnapshot(directory),requestedKey:requestedKey,requestedWork:requestedWork,unblock:unblock));

/// Read capture once on explicit entry. Save creates only a new sanitized copy.
class ArchiveTaskReportDialog extends StatefulWidget {
  final ArchiveTaskSnapshot reader;
  final String requestedKey, requestedWork;
  final ArchiveManualUnblock? unblock;
  final Future<Directory?> Function()? outputDirectory;
  const ArchiveTaskReportDialog({super.key,required this.reader,
    required this.requestedKey,required this.requestedWork,this.outputDirectory,this.unblock});
  @override State<ArchiveTaskReportDialog> createState()=>_ArchiveTaskReportDialogState();
}

class _ArchiveTaskReportDialogState extends State<ArchiveTaskReportDialog> {
  String? _json, _status;
  bool _saving=false, _recovering=false;
  Future<void> _unblock() async {
    final helper=widget.unblock;
    if(helper==null || _recovering || _saving)return;
    setState(()=>_recovering=true);
    try {
      final preview=await helper.preview(widget.requestedKey);
      if(!mounted)return;
      final consent=await showDialog<bool>(context:context,builder:(ctx)=>Shortcuts(
        shortcuts:const {_UnblockRepeat():DoNothingAndStopPropagationIntent()},
        child:AlertDialog(title:const Text('人工解除本地阻塞'),
          content:Text('${preview.summary}\n旧云任务可能仍在执行；以后可能重复转存。保留原journal，备份后仅释放全局active，不会启动当前解压。'),
          actions:[TextButton(autofocus:true,onPressed:()=>Navigator.pop(ctx,false),child:const Text('取消')),
            TextButton(onPressed:()=>Navigator.pop(ctx,true),child:const Text('确认承担风险并解除'))])));
      if(consent!=true || !mounted)return;
      final result=await helper.release(preview);
      if(mounted)setState(()=>_status=result);
    } catch(e) {
      final code=e is ArchiveUnblockFailure?e.code:'BUSY_OR_IO_ERROR';
      if(mounted)setState(()=>_status='未确认解除成功（$code）。已停止，不会自动重试；若发生写入异常，请先核查本地状态。');
    } finally {if(mounted)setState(()=>_recovering=false);}
  }
  @override void initState(){super.initState();_capture();}
  Future<void> _capture() async {
    try {
      final report=await widget.reader.capture(requestedKey:widget.requestedKey,
        requestedWork:widget.requestedWork,appBuild:'8222');
      if(mounted)setState(()=>_json=const JsonEncoder.withIndent('  ').convert(report));
    } catch (_) {if(mounted)setState(()=>_status='本地快照读取失败；未修改任务记录');}
  }
  Future<void> _save() async {
    if(_saving || _recovering || _json==null)return;
    setState(()=>_saving=true);
    try {
      final root=await (widget.outputDirectory ?? getExternalStorageDirectory)();
      if(root==null)throw const FileSystemException('report-directory-unavailable');
      // This directory is unrelated to resource-discovery-v2 and never a fallback.
      final folder=Directory('${root.path}/archive-task-reports-v1');
      await folder.create(recursive:true);
      final name='report-${DateTime.now().toUtc().microsecondsSinceEpoch}-${Random.secure().nextInt(1<<30)}.json';
      final file=File('${folder.path}/$name');
      if(await file.exists())throw const FileSystemException('report-name-conflict');
      await file.writeAsString(_json!,flush:true);
      final digest=sha256.convert(utf8.encode(_json!)).toString();
      if(mounted)setState(()=>_status='已保存脱敏报告\n${file.path}\nSHA-256: $digest');
    } catch (_) {
      if(mounted)setState(()=>_status='报告保存失败；屏幕快照仍可查看，任务记录未修改');
    } finally {if(mounted)setState(()=>_saving=false);}
  }
  @override Widget build(BuildContext context)=>PopScope(canPop:!_recovering,child:Dialog(child:SizedBox(width:850,height:650,
    child:Padding(padding:const EdgeInsets.all(16),child:Column(crossAxisAlignment:CrossAxisAlignment.start,children:[
      const Text('本地任务状态 · 临时只读诊断',style:TextStyle(fontSize:22)),
      const Text('读取不查询云端或提交任务；人工解除需另行确认。'),
      const SizedBox(height:10),
      Expanded(child:SingleChildScrollView(child:SelectableText(_json ?? '正在读取本地快照…',style:const TextStyle(fontSize:13)))),
      if(_status!=null)SelectableText(_status!,style:const TextStyle(fontSize:13)),
      if(widget.unblock!=null && widget.unblock!.eligible()) TextButton(onPressed:!_recovering && !_saving?_unblock:null,child:Text(_recovering?'正在核对本地恢复…':'人工解除异常阻塞')),
      Row(children:[
        TvTile(onPressed:_json!=null && !_saving && !_recovering?_save:(){},child:Padding(padding:const EdgeInsets.all(12),child:Text(_saving?'正在保存…':'保存脱敏报告'))),
        const SizedBox(width:20),
        TvTile(autofocus:true,onPressed:()=>_recovering?null:Navigator.pop(context),child:const Padding(padding:EdgeInsets.all(12),child:Text('返回')))])
    ])))));
}

class _UnblockRepeat extends ShortcutActivator {
  const _UnblockRepeat();
  @override String debugDescribeKeys()=> 'Unblock activation repeats';
  @override Iterable<LogicalKeyboardKey> get triggers=>AppCardKeys.validationKeys;
  @override bool accepts(KeyEvent event,HardwareKeyboard state)=>event is KeyRepeatEvent && AppCardKeys.validationKeys.contains(event.logicalKey);
}
