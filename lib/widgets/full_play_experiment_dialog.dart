import 'dart:convert';
import 'package:flutter/material.dart';
import '../playback/full_play_experiment.dart';
import '../playback/pansou.dart';
import '../playback/quark_resolver.dart';
import '../playback/resource.dart';
import 'tv_tile.dart';

class FullPlayExperimentDialog extends StatefulWidget {
  final QuarkShareResolver resolver;
  const FullPlayExperimentDialog({super.key,required this.resolver});
  @override
  State<FullPlayExperimentDialog> createState()=>_FullPlayExperimentDialogState();
}
class _FullPlayExperimentDialogState extends State<FullPlayExperimentDialog> {
  static bool _executing=false;
  final _cancel=Cancellation();
  final _rows=<Map<String,Object?>>[];
  final _parents=<String>['0'];
  final _capture=DateTime.now().microsecondsSinceEpoch.toString();
  List<ShareFile>? _files;
  bool _loading=false,_busy=false,_started=false;
  String? _message;
  int _sequence=0;
  void _emit(Map<String,Object?> row){
    final safe={'capture':_capture,'epochMs':DateTime.now().millisecondsSinceEpoch,
      'sequence':_sequence++,...row};
    debugPrint('LTV_FULLPLAY_AB ${jsonEncode(safe)}');
    if(mounted)setState((){if(_rows.length>=150)_rows.removeAt(0);_rows.add(safe);});
  }
  Future<void> _browse(String parent,{bool back=false})async{
    if(_loading || _busy)return;
    setState(()=>_loading=true);
    try{
      final rows=await widget.resolver.experimentalFullPlayDirectory(parent,_cancel);
      if(!mounted)return;
      setState((){
        if(back){_parents.removeLast();}else if(_parents.last!=parent){_parents.add(parent);}
        // Only folders and the exact target are shown; no recursive search.
        _files=rows.where((f)=>f.directory || f.isVideo && f.size==FullPlayExperiment.targetBytes).toList();
        _message='当前目录：${_files!.where((f)=>!f.directory).length}个90.4GB匹配文件。只读取您主动进入的目录。';
      });
      _emit({'event':'directory','depth':_parents.length-1,'rows':rows.length,
        'targetMatches':rows.where((f)=>f.isVideo && f.size==FullPlayExperiment.targetBytes).length});
    }catch(e){if(mounted)setState(()=>_message=e is PlaybackFailure?e.message:'目录读取失败');}
    finally{if(mounted)setState(()=>_loading=false);}
  }
  Future<void> _run(ShareFile file)async{
    if(_busy || _executing || _started)return;
    final confirmed=await showDialog<bool>(context:context,builder:(context)=>AlertDialog(
      title:const Text('确认个人网盘目标'),
      content:Text('${file.name}\n${file.size}字节；时长${file.duration.toStringAsFixed(0)}秒。\n仅取址；完整直链兼容Range才运行A/B各最多30秒，显著差异最多再核实一组。不会播放或修改文件。'),
      actions:[TextButton(onPressed:()=>Navigator.pop(context,false),child:const Text('取消')),
        TextButton(onPressed:()=>Navigator.pop(context,true),child:const Text('确认并验证'))]));
    if(confirmed!=true || !mounted)return;
    _executing=true;setState((){_busy=true;_started=true;});
    try{await FullPlayExperiment(widget.resolver,_cancel,_emit).run(file);}
    finally{_executing=false;if(mounted)setState(()=>_busy=false);}
  }
  @override
  Widget build(BuildContext context)=>Dialog(child:SizedBox(width:900,child:Padding(
    padding:const EdgeInsets.all(20),child:Column(mainAxisSize:MainAxisSize.min,children:[
      const Text('临时：正常播放接口 file/v2/play 实测'),
      const Text('请选择个人网盘内90,416,675,890字节《阿甘正传》。不转存、不解压、不启动Player。'),
      if(_files==null && !_loading)TvTile(autofocus:true,onPressed:()=>_browse('0'),
        child:const Padding(padding:EdgeInsets.all(12),child:Text('打开个人网盘（只读）'))),
      if(_loading)const Text('只读加载当前目录…'),
      if(_message!=null && !_started)Text(_message!),
      if(_files!=null && !_started && !_loading)Flexible(child:ListView(shrinkWrap:true,children:[
        if(_parents.length>1)TvTile(onPressed:()=>_browse(_parents[_parents.length-2],back:true),
          child:const Padding(padding:EdgeInsets.all(10),child:Text('上一级'))),
        for(final file in _files!)TvTile(key:ValueKey(file.identity.id),
          onPressed:()=>file.directory?_browse(file.id):_run(file),
          child:Padding(padding:const EdgeInsets.all(10),child:Text('${file.directory?"文件夹":"验证目标"}：${file.name}'))),
      ])),
      if(_started)Text(_busy?'正常取址/测速中；BACK可取消':'本次验证结束'),
      if(_started && _rows.isNotEmpty)Flexible(child:SingleChildScrollView(child:Text(
        const JsonEncoder.withIndent('  ').convert(_rows),style:const TextStyle(fontSize:14)))),
      TextButton(onPressed:()=>Navigator.pop(context),child:const Text('返回（取消未完成实验）')),
    ]))));
  @override
  void dispose(){_cancel.cancel();super.dispose();}
}
