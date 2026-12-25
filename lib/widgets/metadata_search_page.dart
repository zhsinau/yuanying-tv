import 'ui_style.dart';
import 'search_shell.dart';
import 'launcher_search_keyboard.dart';
import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../models/content_item.dart';
import '../providers/metadata_search.dart';
import '../providers/local_metadata_index.dart';
import '../providers/discovery_service.dart';
import '../providers/discovery_hub.dart';
import '../providers/douban_feed.dart';
import 'content_grid.dart';
import 'discovery_widgets.dart';
import 'tv_tile.dart';
import 'navigation_row.dart';

class MetadataSearchPage extends StatefulWidget {
  final String type;
  final MetadataSearchController? controller;
  final Future<void> Function(ContentItem)? onOpen;
  const MetadataSearchPage({super.key,this.type='movie',this.controller,this.onOpen});
  @override State<MetadataSearchPage> createState()=>_MetadataSearchPageState();
}
class _MetadataSearchPageState extends State<MetadataSearchPage> with WidgetsBindingObserver {
  late final MetadataSearchController _controller;
  final _text=TextEditingController();
  final _input=FocusNode(debugLabel:'Metadata input'),_ime=FocusNode(debugLabel:'Metadata system keyboard');
  final _backNode=FocusNode(debugLabel:'Metadata back'),_keyboardToggle=FocusNode(),_systemToggle=FocusNode(),_submit=FocusNode();
  final _grid=GlobalKey<ContentGridState>();
  final _suggestNodes=<String,FocusNode>{};
  final _keyNodes=List.generate(39,(i)=>FocusNode(debugLabel:'Latin key $i'));
  bool _keyboard=true,_system=false,_hadIme=false,_hold=false;
  int _lastKey=0;
  String? _lastSuggestion;
  List<ContentItem> _shownItems=[];
  List<SearchSuggestion> _shownSuggestions=[];
  String _shownQuery='';
  MetadataLookup _lookup(){
    final tmdb=context.read<DiscoveryService>().searchMetadata;
    Object? api;
    try{api=context.read<DiscoveryHub>().douban.api;}on ProviderNotFoundException{api=null;}
    return api is DoubanFeedApi?doubanFirstLookup(tmdb,api.search):tmdb;
  }
  @override void initState(){
    super.initState();WidgetsBinding.instance.addObserver(this);
    _controller=widget.controller??MetadataSearchController(
      lookup:_lookup(),provider:IqiyiSuggestion(),preferences:context.read<SharedPreferences>(),
      local:(q,t)=>context.read<LocalMetadataIndex>().suggest(q,t),type:widget.type);
    _controller.addListener(_changed);_shownItems=_controller.items;_shownSuggestions=_controller.suggestions;
    if(widget.controller==null)unawaited(context.read<LocalMetadataIndex>().initialize().then((_){if(mounted)_controller.refreshLocal();}));
  }
  /// A suggestion was chosen: its first poster is what OK should act on next.
  bool _toResults=false;
  void _changed(){if(!mounted)return;
    if(_toResults&&_controller.state!=MetadataSearchState.searching){
      _toResults=false;
      // Not when the viewer has moved on in the meantime.
      if(_controller.items.isNotEmpty)WidgetsBinding.instance.addPostFrameCallback((_){
        if(mounted&&_submit.hasFocus)_grid.currentState?.focusFirst();
      });
    }
    setState((){
    if(_shownQuery!=_controller.query){_hold=false;_shownQuery=_controller.query;}
    if(!_hold){_shownItems=List.of(_controller.items);_shownSuggestions=List.of(_controller.suggestions);}
    else if(_controller.items.length>_shownItems.length && _shownItems.asMap().entries.every((e)=>_controller.items[e.key].key==e.value.key)){
      _shownItems=List.of(_controller.items);
    }
  });}
  void _edit(String value,{bool submit=false}){
    if(!submit)_toResults=false;
    _hold=false;_text.text=value;_text.selection=TextSelection.collapsed(offset:value.length);
    _controller.setQuery(value,immediate:submit);_changed();
  }
  void _focusSuggestions(){
    if(_shownSuggestions.isEmpty){if(_keyboard){_submit.requestFocus();}else{_grid.currentState?.focusContent();}return;}
    final key=_shownSuggestions.any((s)=>s.key==_lastSuggestion)?_lastSuggestion:_shownSuggestions.first.key;
    final node=_suggestNodes[key];if(node?.context!=null)node!.requestFocus();
  }
  void _focusLeft(){if(_shownSuggestions.isNotEmpty){_focusSuggestions();}else if(_keyboard){_keyNodes[_lastKey].requestFocus();}else{_input.requestFocus();}}
  void _hideSystem(){
    SystemChannels.textInput.invokeMethod<void>('TextInput.hide');_ime.unfocus();
    if(mounted)setState((){_system=false;_hadIme=false;});
    WidgetsBinding.instance.addPostFrameCallback((_){if(mounted)_input.requestFocus();});
  }
  void _leaveSystem(VoidCallback destination){
    _hideSystem();WidgetsBinding.instance.addPostFrameCallback((_){if(mounted)destination();});
  }
  @override void didChangeAppLifecycleState(AppLifecycleState state){
    if(state!=AppLifecycleState.resumed)_controller.pause();
  }
  @override void didChangeMetrics(){
    final bottom=WidgetsBinding.instance.platformDispatcher.views.first.viewInsets.bottom;
    if(_system&&bottom>0)_hadIme=true;
    if(_system&&_hadIme&&bottom==0)WidgetsBinding.instance.addPostFrameCallback((_){if(mounted&&_system)_hideSystem();});
  }
  Future<bool> _back() async {
    if(_system){_hideSystem();return false;}
    if(_keyboard){setState(()=>_keyboard=false);_input.requestFocus();return false;}
    return true;
  }
  Future<void> _open(ContentItem item) async {
    _hold=true;_controller.pause();
    try{
      if(widget.onOpen!=null){await widget.onOpen!(item);}else{
        final hub=context.read<DiscoveryHub>(),tmdb=context.read<DiscoveryService>();
        await showDialog(context:context,builder:(_)=>MediaDetails(media:item,
          loadDetail:item.originProvider=='douban'?(i)=>hub.detail('douban',i,tmdb):tmdb.detail));
      }
    }finally{if(mounted)setState((){});}
  }
  Future<void> _select(SearchSuggestion suggestion) async {
    if(suggestion.item!=null){await _open(suggestion.item!);return;}
    _toResults=true;_edit(suggestion.title,submit:true);_hold=false;
    if(_system)_hideSystem();if(mounted)setState(()=>_keyboard=false);
    _submit.requestFocus();
  }
  KeyEventResult _inputDirection(LogicalKeyboardKey key){
    if(key==LogicalKeyboardKey.arrowDown){_keyboardToggle.requestFocus();return KeyEventResult.handled;}
    if(key==LogicalKeyboardKey.arrowRight){_focusSuggestions();return KeyEventResult.handled;}
    if(key==LogicalKeyboardKey.arrowUp){_backNode.requestFocus();return KeyEventResult.handled;}
    return KeyEventResult.ignored;
  }
  // The 字母键盘 / 系统键盘 / 搜索 row sits between the input and the letter grid.
  KeyEventResult _rowDirection(LogicalKeyboardKey key){
    if(key==LogicalKeyboardKey.arrowDown){if(_keyboard){_keyNodes[_lastKey].requestFocus();}else{_focusSuggestions();}return KeyEventResult.handled;}
    if(key==LogicalKeyboardKey.arrowUp){_input.requestFocus();return KeyEventResult.handled;}
    return KeyEventResult.ignored;
  }
  void _showSystem(){setState((){_system=true;_keyboard=false;});WidgetsBinding.instance.addPostFrameCallback((_){if(mounted)_ime.requestFocus();});}
  Widget _keyboardView()=>LauncherSearchKeyboard(text:_text.text,nodes:_keyNodes,
    onFocused:(i)=>_lastKey=i,onEdit:_edit,
    onClose:(){setState(()=>_keyboard=false);_input.requestFocus();},
    onUp:_keyboardToggle.requestFocus,onDown:_submit.requestFocus,onRight:_focusSuggestions);
  String _kind(ContentItem i)=>i.contentType=='variety'?'综艺':i.isTv?'电视剧':'电影';
  String get _status=>switch(_controller.state){
    MetadataSearchState.empty=>'输入片名、拼音或首字母',MetadataSearchState.searching=>'正在查询影视资料…',MetadataSearchState.results=>'${_controller.items.length} 个作品',
    MetadataSearchState.zeroResult=>'暂未找到匹配作品，可换用中文片名或原名',MetadataSearchState.authRequired=>'请在设置中配置 TMDB',
    MetadataSearchState.doubanUnavailable=>'豆瓣暂时无法搜索，请稍后再试',
    MetadataSearchState.networkError=>'影视资料连接失败，可重试；本地联想仍可使用',MetadataSearchState.offlineCache=>'显示缓存结果 · 联网更新暂不可用'};
  void _showKeyboard() {
    if (_system) _hideSystem();
    setState(() {
      _system = false;
      _keyboard = true;
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _keyNodes[_lastKey].requestFocus();
    });
  }

  Widget _suggestions() => ListView(children: [
        for (final suggestion in _shownSuggestions.take(20))
          Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: SizedBox(
                  height: 38,
                  child: TvTile(
                      focusNode: _suggestNodes.putIfAbsent(
                          suggestion.key,
                          () => FocusNode(
                              debugLabel: 'Suggestion ${suggestion.title}')),
                      enlarge: false,
                      focusOutline: true,
                      onFocusChanged: (focus) {
                        if (focus) {
                          _lastSuggestion = suggestion.key;
                          _hold = true;
                        }
                      },
                      onDirection: (key) {
                        final visible = _shownSuggestions.take(20).toList(),
                            i = visible.indexOf(suggestion);
                        if (key == LogicalKeyboardKey.arrowRight) {
                          _grid.currentState?.focusContent();
                          return KeyEventResult.handled;
                        }
                        if (key == LogicalKeyboardKey.arrowLeft) {
                          _input.requestFocus();
                          return KeyEventResult.handled;
                        }
                        if (key == LogicalKeyboardKey.arrowUp && i == 0) {
                          _backNode.requestFocus();
                          return KeyEventResult.handled;
                        }
                        return KeyEventResult.ignored;
                      },
                      onPressed: () => _select(suggestion),
                      child: Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 10),
                          child: Align(
                              alignment: Alignment.centerLeft,
                              child: Text(
                                  '${suggestion.title}${suggestion.item == null ? '' : ' · ${suggestion.item!.year}${_controller.type == 'all' ? ' · ${_kind(suggestion.item!)}' : ''}'}',
                                  style: UiStyle.searchMain,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis))))))
      ]);
  @override
  Widget build(BuildContext context) => SearchShell(
      child: WillPopScope(
          onWillPop: _back,
          child: Scaffold(
              backgroundColor: const Color(0xFF12151C),
              body: SafeArea(
                  child: Padding(
                      padding: const EdgeInsets.all(16),
                      child: Column(children: [
                        NavigationRow(
                            onUp: () {},
                            onDown: _input.requestFocus,
                            child: Row(children: [
                              const Text('影视搜索', style: UiStyle.searchMain),
                              const SizedBox(width: 16),
                              for (final kind in [
                                ('movie', '电影'),
                                ('tv', '电视剧'),
                                ('variety', '综艺'),
                                ('all', '全部影视')
                              ])
                                Padding(
                                    padding: const EdgeInsets.only(right: 6),
                                    child: SizedBox(
                                        width: 82,
                                        height: 34,
                                        child: TvTile(
                                            selected:
                                                _controller.type == kind.$1,
                                            onPressed: () {
                                              _hold = false;
                                              _controller.setType(kind.$1);
                                            },
                                            child: Center(
                                                child: Text(kind.$2,
                                                    style:
                                                        UiStyle.searchMain))))),
                              const Spacer(),
                              SizedBox(
                                  width: 80,
                                  height: 34,
                                  child: TvTile(
                                      focusNode: _backNode,
                                      onPressed: () => Navigator.pop(context),
                                      child: const Center(
                                          child: Text('返回',
                                              style: UiStyle.searchMain))))
                            ])),
                        const SizedBox(height: 12),
                        Expanded(
                            child: Row(
                                crossAxisAlignment: CrossAxisAlignment.stretch,
                                children: [
                              SizedBox(
                                  width: 340,
                                  child: Column(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.stretch,
                                      children: [
                                        if (_system)
                                          CallbackShortcuts(
                                              bindings: {
                                                const SingleActivator(
                                                    LogicalKeyboardKey
                                                        .arrowRight): () =>
                                                    _leaveSystem(() => _grid.currentState?.focusContent()),
                                                const SingleActivator(
                                                    LogicalKeyboardKey
                                                        .arrowDown): () =>
                                                    _leaveSystem(
                                                        _submit.requestFocus),
                                                const SingleActivator(
                                                    LogicalKeyboardKey
                                                        .arrowUp): () =>
                                                    _leaveSystem(
                                                        _backNode.requestFocus),
                                              },
                                              child: TextField(
                                                  controller: _text,
                                                  focusNode: _ime,
                                                  maxLines: 1,
                                                  style: UiStyle.searchMain,
                                                  onChanged: (s) {
                                                    if (_text.value.composing
                                                            .isValid &&
                                                        !_text.value.composing
                                                            .isCollapsed)
                                                      return;
                                                    _hold = false;
                                                    _controller.setQuery(s);
                                                  },
                                                  onSubmitted: (s) {
                                                    _edit(s, submit: true);
                                                    _hideSystem();
                                                  },
                                                  textInputAction:
                                                      TextInputAction.search,
                                                  decoration:
                                                      const InputDecoration(
                                                          hintText:
                                                              '片名 / 拼音 / 首字母')))
                                        else
                                          SizedBox(
                                              height: 42,
                                              child: TvTile(
                                                  autofocus: true,
                                                  focusNode: _input,
                                                  onDirection: _inputDirection,
                                                  onPressed: _showKeyboard,
                                                  child: Padding(
                                                      padding: const EdgeInsets
                                                          .symmetric(
                                                          horizontal: 10),
                                                      child: Align(
                                                          alignment: Alignment
                                                              .centerLeft,
                                                          child: Text(
                                                              _text.text.isEmpty
                                                                  ? '输入片名 / 拼音 / 首字母'
                                                                  : _text.text,
                                                              style: UiStyle
                                                                  .searchMain,
                                                              maxLines: 1,
                                                              overflow: TextOverflow
                                                                  .ellipsis))))),
                                        const SizedBox(height: 6),
                                        Row(children: [
                                          Expanded(
                                              child: SizedBox(
                                                  height: 30,
                                                  child: TvTile(
                                                      focusNode:
                                                          _keyboardToggle,
                                                      onDirection: _rowDirection,
                                                      onPressed: _showKeyboard,
                                                      child: const Center(
                                                          child: Text('字母键盘',
                                                              style: UiStyle
                                                                  .searchMain))))),
                                          const SizedBox(width: 6),
                                          Expanded(
                                              child: SizedBox(
                                                  height: 30,
                                                  child: TvTile(
                                                      focusNode: _systemToggle,
                                                      onDirection: _rowDirection,
                                                      onPressed: _showSystem,
                                                      child: const Center(
                                                          child: Text('系统键盘',
                                                              style: UiStyle
                                                                  .searchMain))))),
                                          const SizedBox(width: 6),
                                          Expanded(
                                              child: SizedBox(
                                                  height: 30,
                                                  child: TvTile(
                                                      focusNode: _submit,
                                                      onDirection: (k) {
                                                        if (k ==
                                                                LogicalKeyboardKey
                                                                    .arrowDown ||
                                                            k ==
                                                                LogicalKeyboardKey
                                                                    .arrowUp)
                                                          return _rowDirection(k);
                                                        if (k ==
                                                            LogicalKeyboardKey
                                                                .arrowRight) {
                                                          _grid.currentState
                                                              ?.focusContent();
                                                          return KeyEventResult
                                                              .handled;
                                                        }
                                                        return KeyEventResult
                                                            .ignored;
                                                      },
                                                      onPressed: () {
                                                        _edit(_text.text,
                                                            submit: true);
                                                        setState(() =>
                                                            _keyboard = false);
                                                      },
                                                      child: const Center(
                                                          child: Text('搜索',
                                                              style: UiStyle
                                                                  .searchMain))))),
                                        ]),
                                        const SizedBox(height: 10),
                                        if (_keyboard) _keyboardView(),
                                        if (_controller.suggestionUnavailable)
                                          const Text('联网联想暂不可用',
                                              style: UiStyle.searchAuxiliary),
                                        Text(_status,
                                            style: UiStyle.searchAuxiliary),
                                        SizedBox(
                                            height: 30,
                                            child: TvTile(
                                                onPressed: () {
                                                  _hold = false;
                                                  _changed();
                                                  setState(
                                                      () => _keyboard = false);
                                                  _grid.currentState
                                                      ?.focusContent();
                                                },
                                                child: const Center(
                                                    child: Text('查看结果 →',
                                                        style: UiStyle
                                                            .searchMain))))
                                      ])),
                              const SizedBox(width: 20),
                              Expanded(
                                  child: Column(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.stretch,
                                      children: [
                                    const Text('联想作品',
                                        style: UiStyle.searchMain),
                                    const SizedBox(height: 10),
                                    if (_keyboard || _shownItems.isEmpty)
                                      Expanded(child: _suggestions())
                                    else if (_shownSuggestions.isNotEmpty)
                                      SizedBox(
                                          height: 100, child: _suggestions()),
                                    if (!_keyboard)
                                      Expanded(
                                          child: Focus(
                                              onFocusChange: (focused) {
                                                if (focused) _hold = true;
                                              },
                                              child: ContentGrid(
                                                  key: _grid,
                                                  fullScreen: true,
                                                  gridSubtitle: true,
                                                  columnCount: 3,
                                                  items: _shownItems,
                                                  onOpen: _open,
                                                  onUp: _backNode.requestFocus,
                                                  onLeft: _focusLeft,
                                                  loadMore:
                                                      _controller.loadMore,
                                                  hasMore: _controller.hasMore,
                                                  loading: _controller.state ==
                                                          MetadataSearchState
                                                              .searching ||
                                                      _controller.loadingMore,
                                                  emptyMessage: _status,
                                                  subtitle: (i) =>
                                                      '${i.year} · ${_kind(i)}',
                                                  sceneId: 'metadata-search',
                                                  onRetry: () async {
                                                    _hold = false;
                                                    _edit(_text.text,
                                                        submit: true);
                                                  })))
                                  ]))
                            ]))
                      ]))))));
  @override void dispose(){
    WidgetsBinding.instance.removeObserver(this);_controller.removeListener(_changed);if(widget.controller==null)_controller.dispose();
    _text.dispose();for(final f in [_input,_ime,_backNode,_keyboardToggle,_systemToggle,_submit,..._suggestNodes.values,..._keyNodes])f.dispose();super.dispose();
  }
}
