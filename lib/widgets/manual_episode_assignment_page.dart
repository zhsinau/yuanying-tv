import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../playback/episode_binding.dart';
import '../playback/manual_episode_assignment.dart';
import '../playback/serial_content_controller.dart';
import 'tv_tile.dart';

/// A small TV form, not a second source browser. Saving changes intent only.
class ManualEpisodeAssignmentPage extends StatefulWidget {
  final SerialContentController model;
  final List<EpisodeSnapshotFile> files;
  final String accountScope;
  final Set<String> verifiedVideos;
  final bool single;
  final int? season;
  const ManualEpisodeAssignmentPage({super.key,required this.model,
    required this.files,required this.accountScope,this.verifiedVideos=const {},
    this.single=false,this.season});
  @override
  State<ManualEpisodeAssignmentPage> createState()=>_AssignmentState();
}

class _AssignmentState extends State<ManualEpisodeAssignmentPage> {
  final selected=<int>{};
  final numbers=<int,int?>{};
  final nodes=<String,FocusNode>{};
  int? season;
  bool saving=false;
  String? error;
  FocusNode node(String key)=>nodes.putIfAbsent(key,()=>FocusNode(debugLabel:'Assignment $key'));
  @override
  void initState(){super.initState();season=widget.season;
    for(var i=0;i<widget.files.length;i++) numbers[i]=suggestedEpisode(widget.files[i].file);
    if(widget.single && widget.files.isNotEmpty) selected.add(0);
  }
  @override
  void dispose(){for(final n in nodes.values)n.dispose();super.dispose();}
  Widget tile(String id,String text,VoidCallback action,{bool initial=false})=>TvTile(
    key:ValueKey(id),focusNode:node(id),autofocus:initial,focusOutline:true,
    onPressed:(){if(!saving)action();},onFocusChanged:(f){if(f)WidgetsBinding.instance.addPostFrameCallback((_){
      final c=node(id).context;if(mounted && node(id).hasFocus && c!=null)Scrollable.ensureVisible(c,alignment:.5,duration:Duration.zero);
    });},onDirection:(k){
      final order=['season',for(var i=0;i<widget.files.length;i++) ...['select:$i','number:$i'],'save','back'];
      final index=order.indexOf(id);
      int? next;
      if(k==LogicalKeyboardKey.arrowLeft && id.startsWith('number:'))next=index-1;
      if(k==LogicalKeyboardKey.arrowRight && id.startsWith('select:'))next=index+1;
      if(k==LogicalKeyboardKey.arrowUp) next=id.startsWith('number:')||id.startsWith('select:')?index-2:index-1;
      if(k==LogicalKeyboardKey.arrowDown) next=id.startsWith('select:')||id.startsWith('number:')?
        (int.parse(id.split(':').last)==widget.files.length-1?order.indexOf('save'):index+2):index+1;
      if(next!=null){if(next<0)next=0;if(next>=order.length)next=order.length-1;
        node(order[next]).requestFocus();return KeyEventResult.handled;}
      return KeyEventResult.ignored;
    },child:Padding(padding:const EdgeInsets.all(12),child:Text(text,maxLines:2,overflow:TextOverflow.ellipsis)));
  Future<void> submit() async {
    if(selected.isEmpty){setState(()=>error='请选择视频文件');return;}
    if(selected.any((i)=>numbers[i]==null)){setState(()=>error='请填写每个文件的目标集数');return;}
    final rows=[for(final i in selected) ManualEpisodeAssignment(contentKey:widget.model.content.key,
      kind:widget.model.manualKind,season:season,episode:numbers[i]!,file:widget.files[i].file,
      accountScope:widget.files[i].file.accountOwned?widget.accountScope:'',
      extensionRescue:!widget.files[i].file.isVideo && widget.verifiedVideos.contains(widget.files[i].file.identity.id))];
    if(rows.map((r)=>r.key).toSet().length!=rows.length){setState(()=>error='目标集数重复，请修正后保存');return;}
    final replacing=rows.where((r)=>widget.model.manualAssignments.containsKey(r.key)).toList();
    if(replacing.isNotEmpty){
      final yes=await showDialog<bool>(context:context,builder:(c)=>AlertDialog(
        title:const Text('替换已有人工指定？'),content:Text(replacing.map((r)=>r.label).join('、')),
        actions:[TvTile(autofocus:true,onPressed:()=>Navigator.pop(c,false),child:const Padding(padding:EdgeInsets.all(12),child:Text('取消'))),
          TvTile(onPressed:()=>Navigator.pop(c,true),child:const Padding(padding:EdgeInsets.all(12),child:Text('替换')))]));
      if(yes!=true || !mounted)return;
    }
    setState((){saving=true;error=null;});
    try {await widget.model.assignEpisodes(rows);if(mounted)Navigator.pop(context,true);}
    catch(_){if(mounted)setState(()=>error='保存失败，原指定保持不变，请重试');}
    finally{if(mounted)setState(()=>saving=false);}
  }
  @override
  Widget build(BuildContext context)=>WillPopScope(onWillPop:()async=>!saving,child:Scaffold(
    backgroundColor:const Color(0xFF12151C),body:SafeArea(child:Padding(padding:const EdgeInsets.all(24),
      child:Column(crossAxisAlignment:CrossAxisAlignment.stretch,children:[
        Text('${widget.model.content.title} · ${widget.single?"设为第X集":"批量指定集数"}',style:const TextStyle(fontSize:24)),
        const Text('仅改变所选集数的播放文件；播放时仍需验证'),
        if(error!=null)Text(error!,style:const TextStyle(color:Colors.amber)),
        tile('season',season==null?'目标季：未指定（不推断第1季）':'目标季：$season',()async{
          final n=await editEpisodeNumber(context,initial:season,seasonMode:true);
          if(mounted && n!=null)setState(()=>season=n<0?null:n);
        },initial:true),
        Expanded(child:ListView(children:[for(var i=0;i<widget.files.length;i++)Row(children:[
          Expanded(child:tile('select:$i','${selected.contains(i)?"✓ ":""}${widget.files[i].file.name}\n${widget.files[i].file.share.name}',(){setState((){selected.contains(i)?selected.remove(i):selected.add(i);});})),
          SizedBox(width:200,child:tile('number:$i','${numbers[i]==null?"指定集数":"第${numbers[i]}集"}${widget.model.manualAssignments.containsKey("${season ?? 'unseasoned'}:${numbers[i]}")?" · 将替换":""}',()async{
            final n=await editEpisodeNumber(context,initial:numbers[i]);if(mounted && n!=null)setState(()=>numbers[i]=n);
          }))
        ])])),
        Row(children:[Expanded(child:tile('save',saving?'正在保存…':'保存 ${selected.length} 个指定',submit)),
          Expanded(child:tile('back','取消',()=>Navigator.pop(context)))]),
      ])))));
}

/// D-pad keypad; avoids depending on an Android IME being installed or focused.
Future<int?> editEpisodeNumber(BuildContext context,{int? initial,bool seasonMode=false})=>
  showDialog<int>(context:context,builder:(ctx)=>_NumberPad(initial:initial,seasonMode:seasonMode));
class _NumberPad extends StatefulWidget {
  final int? initial;final bool seasonMode;
  const _NumberPad({this.initial,required this.seasonMode});
  @override State<_NumberPad> createState()=>_NumberPadState();
}
class _NumberPadState extends State<_NumberPad>{
  late String value=widget.initial?.toString() ?? '';
  final nodes=List.generate(15,(_)=>FocusNode());
  @override void dispose(){for(final n in nodes)n.dispose();super.dispose();}
  @override Widget build(BuildContext context){final labels=['1','2','3','4','5','6','7','8','9','删除','0','完成','取消','清空',widget.seasonMode?'未指定':''];
    return Dialog(child:SizedBox(width:380,height:430,child:Padding(padding:const EdgeInsets.all(16),child:Column(children:[
      Text('${widget.seasonMode?"目标季":"目标集数"}：${value.isEmpty?"请输入":value}',style:const TextStyle(fontSize:24)),
      Expanded(child:GridView.count(crossAxisCount:3,childAspectRatio:1.8,children:[for(var i=0;i<labels.length;i++)TvTile(
        key:ValueKey('number-pad:$i'),focusNode:nodes[i],autofocus:i==0,focusOutline:true,onDirection:(k){
          int? n;if(k==LogicalKeyboardKey.arrowUp)n=i-3;if(k==LogicalKeyboardKey.arrowDown)n=i+3;
          if(k==LogicalKeyboardKey.arrowLeft && i%3>0)n=i-1;if(k==LogicalKeyboardKey.arrowRight && i%3<2)n=i+1;
          if(n!=null){if(n>=0 && n<nodes.length)nodes[n].requestFocus();return KeyEventResult.handled;}return KeyEventResult.ignored;
        },onPressed:(){if(i<9 || i==10){setState(()=>value=value.length<3?value+labels[i]:value);}
          else if(i==9)setState(()=>value=value.isEmpty?'':value.substring(0,value.length-1));
          else if(i==11){final n=int.tryParse(value);if(n!=null && n>=(widget.seasonMode?0:1) && n<=(widget.seasonMode?99:999))Navigator.pop(context,n);}
          else if(i==12)Navigator.pop(context);else if(i==13)setState(()=>value='');else if(i==14 && widget.seasonMode)Navigator.pop(context,-1);
        },child:Center(child:Text(labels[i])))]))
    ]))));
  }
}
