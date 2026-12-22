import '../ui_style.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../../providers/local_metadata_index.dart';
import '../../providers/discovery_service.dart';
import '../../providers/discovery_hub.dart';
import '../tv_tile.dart';
import 'focusable_settings_tile.dart';

class MetadataSearchSettingsPage extends StatefulWidget {
  static const routeName='metadata_search_settings';
  const MetadataSearchSettingsPage({super.key});
  @override State<MetadataSearchSettingsPage> createState()=>_MetadataSearchSettingsPageState();
}
class _MetadataSearchSettingsPageState extends State<MetadataSearchSettingsPage> {
  @override void initState(){super.initState();Future.microtask(()=>context.read<LocalMetadataIndex>().initialize());}
  Future<void> _buildIndex() async {
    final index=context.read<LocalMetadataIndex>(),prefs=context.read<SharedPreferences>();
    final hub=context.read<DiscoveryHub>(),tmdb=context.read<DiscoveryService>();
    try {
      final items=await index.availableSnapshot(prefs,[...hub.douban.items,...tmdb.availableCandidates]);
      await index.rebuild(items);
    } catch (_) {
      if(mounted)ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content:Text('索引建立失败，原索引已保留')));
    }
  }
  @override Widget build(BuildContext context){
    final index=context.watch<LocalMetadataIndex>(),prefs=context.read<SharedPreferences>();
    final enabled=prefs.getBool('metadata.suggestion.enabled')??true;
    return Column(children:[
      const Text('影视搜索',style:TextStyle(fontSize: UiStyle.settingsTitleSize)),const Divider(),
      FocusableSettingsTile(autofocus:true,title:const Text('联网智能联想'),trailing:Text(enabled?'开启':'关闭'),onPressed:() async {
        await prefs.setBool('metadata.suggestion.enabled',!enabled);if(mounted)setState((){});
      }),
      const Padding(padding:EdgeInsets.all(12),child:Text('联网联想只辅助片名输入。作品详情仍由现有影视资料源提供。',style:TextStyle(color:Colors.white54,fontSize: UiStyle.settingsBodySize))),
      FocusableSettingsTile(title:Text(index.exists?'本地影视索引：${index.count} 部作品':'本地影视索引：未建立'),onPressed:(){}),
      if(index.busy)const Padding(padding:EdgeInsets.all(12),child:Text('正在处理…')),
      if(!index.busy) ...[
        FocusableSettingsTile(title:Text(index.exists?'重建索引':'建立索引'),onPressed:_buildIndex),
        if(index.exists)FocusableSettingsTile(title:const Text('删除本地索引'),onPressed:index.delete),
      ],
      if(index.error!=null)Padding(padding:const EdgeInsets.all(12),child:Text(index.error!,style:const TextStyle(color:Colors.orangeAccent))),
      const Padding(padding:EdgeInsets.all(12),child:Text('索引为手动快照，不后台更新。删除只移除索引，保留海报、想看和观看记录。',style:TextStyle(color:Colors.white54,fontSize: UiStyle.settingsBodySize))),
      const Spacer(),TvTile(onPressed:()=>Navigator.pop(context),child:const Padding(padding:EdgeInsets.all(10),child:Text('返回')))
    ]);
  }
}
