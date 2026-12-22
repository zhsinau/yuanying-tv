import 'ui_style.dart';
import 'search_shell.dart';
import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../providers/metadata_search.dart';
import 'tv_tile.dart';

/// Shared remote keyboard used by metadata and resource search. Chinese names
/// come from the existing suggestion adapter; failure leaves literal input usable.
class LauncherSearchKeyboard extends StatefulWidget {
  final String text;
  final ValueChanged<String> onEdit;
  final VoidCallback onClose, onUp, onDown, onRight;
  final List<FocusNode>? nodes;
  final ValueChanged<int>? onFocused;
  const LauncherSearchKeyboard(
      {super.key,
      required this.text,
      required this.onEdit,
      required this.onClose,
      required this.onUp,
      required this.onDown,
      required this.onRight,
      this.nodes,
      this.onFocused});
  @override
  State<LauncherSearchKeyboard> createState() => _LauncherSearchKeyboardState();
}

class _LauncherSearchKeyboardState extends State<LauncherSearchKeyboard> {
  late final _owned = List.generate(39, (_) => FocusNode());
  List<FocusNode> get nodes => widget.nodes ?? _owned;
  @override
  Widget build(BuildContext context) {
    final labels = [
      ...List.generate(26, (i) => String.fromCharCode(65 + i)),
      ...List.generate(10, (i) => '$i'),
      '空格',
      '退格',
      '收起'
    ];
    return SizedBox(
        height: 218,
        child: GridView.builder(
            physics: const NeverScrollableScrollPhysics(),
            itemCount: labels.length,
            gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                crossAxisCount: 6,
                mainAxisExtent: 28,
                crossAxisSpacing: 4,
                mainAxisSpacing: 3),
            itemBuilder: (context, i) => TvTile(
                key: ValueKey('search-key-$i'),
                focusNode: nodes[i],
                focusOutline: true,
                onFocusChanged: (f) {
                  if (f) widget.onFocused?.call(i);
                },
                onDirection: (k) {
                  if (k == LogicalKeyboardKey.arrowUp) {
                    i < 6 ? widget.onUp() : nodes[i - 6].requestFocus();
                  } else if (k == LogicalKeyboardKey.arrowDown) {
                    i + 6 < labels.length
                        ? nodes[i + 6].requestFocus()
                        : widget.onDown();
                  } else if (k == LogicalKeyboardKey.arrowLeft) {
                    if (i % 6 > 0) nodes[i - 1].requestFocus();
                  } else if (k == LogicalKeyboardKey.arrowRight) {
                    i % 6 < 5 && i + 1 < labels.length
                        ? nodes[i + 1].requestFocus()
                        : widget.onRight();
                  } else {
                    return KeyEventResult.ignored;
                  }
                  return KeyEventResult.handled;
                },
                onPressed: () {
                  if (i == 38) {
                    widget.onClose();
                    return;
                  }
                  if (i == 37) {
                    final chars = widget.text.runes.toList();
                    if (chars.isNotEmpty) chars.removeLast();
                    widget.onEdit(String.fromCharCodes(chars));
                  } else
                    widget.onEdit(widget.text +
                        (i == 36 ? ' ' : labels[i].toLowerCase()));
                },
                child: Center(
                    child: Text(labels[i],
                        style: UiStyle.searchMain)))));
  }

  @override
  void dispose() {
    for (final n in _owned) n.dispose();
    super.dispose();
  }
}

class ResourceSearchInput extends StatefulWidget {
  final String initial;
  final SuggestionProvider? suggestions;
  final bool suggestionEnabled;
  final bool fullPage;
  final bool nativeKeyboard;
  const ResourceSearchInput(
      {super.key,
      this.initial = '',
      this.suggestions,
      this.suggestionEnabled = true, this.fullPage = false, this.nativeKeyboard = false});
  @override
  State<ResourceSearchInput> createState() => _ResourceSearchInputState();
}

class _ResourceSearchInputState extends State<ResourceSearchInput> with WidgetsBindingObserver {
  late String text = widget.initial;
  late final provider = widget.suggestions ?? IqiyiSuggestion();
  final top = FocusNode(), submit = FocusNode(), toggle = FocusNode(), systemToggle = FocusNode();
  // The keyboard-choice row sits between the input and the letter grid.
  KeyEventResult rowDirection(LogicalKeyboardKey k){
    if(k==LogicalKeyboardKey.arrowDown){if(keyboard){keys.first.requestFocus();}else{suggestionsFocus();}return KeyEventResult.handled;}
    if(k==LogicalKeyboardKey.arrowUp){top.requestFocus();return KeyEventResult.handled;}
    if(k==LogicalKeyboardKey.arrowRight && FocusManager.instance.primaryFocus==submit){suggestionsFocus();return KeyEventResult.handled;}
    return KeyEventResult.ignored;
  }
  List<String> names = [];
  Timer? debounce;
  MetadataCancellation? token;
  bool unavailable = false;
  bool keyboard = true, system = false, hadIme = false;
  @override void initState() {super.initState();if(widget.fullPage)WidgetsBinding.instance.addObserver(this);if(widget.nativeKeyboard){keyboard=false;inputController.text=text;}}
  @override void didChangeMetrics() {
    final bottom=WidgetsBinding.instance.platformDispatcher.views.first.viewInsets.bottom;
    if(system && bottom>0)hadIme=true;
    if(system && hadIme && bottom==0)WidgetsBinding.instance.addPostFrameCallback((_){if(mounted && system)hideSystem();});
  }
  final ime = FocusNode(), backNode = FocusNode();
  final inputController = TextEditingController();
  final keys = List.generate(39, (_) => FocusNode());
  final suggestionNodes = <String,FocusNode>{};
  FocusNode suggestionNode(String name) => suggestionNodes.putIfAbsent(name,()=>FocusNode());
  void hideSystem() {
    SystemChannels.textInput.invokeMethod<void>('TextInput.hide');
    setState((){system=false;hadIme=false;}); top.requestFocus();
  }
  Future<bool> leaveInput() async {
    if (system) {hideSystem();return false;}
    if (keyboard) {setState(()=>keyboard=false);top.requestFocus();return false;}
    return true;
  }
  void suggestionsFocus() {
    if(names.isNotEmpty) suggestionNode(names.first).requestFocus();
    else submit.requestFocus();
  }
  void showSystem(){inputController.text=text;setState((){system=true;keyboard=false;});WidgetsBinding.instance.addPostFrameCallback((_){if(mounted)ime.requestFocus();});}
  Widget fullInput() => SearchShell(child:WillPopScope(onWillPop:leaveInput,child:Scaffold(
    backgroundColor:const Color(0xFF12151C),body:SafeArea(child:Padding(padding:const EdgeInsets.all(16),child:Column(children:[
      Row(children:[const Text('全网搜',style:UiStyle.searchMain),const Spacer(),SizedBox(width:80,height:34,child:TvTile(focusNode:backNode,onPressed:()=>Navigator.pop(context),child:const Center(child:Text('返回'))))]),
      const SizedBox(height:12),Expanded(child:Row(crossAxisAlignment:CrossAxisAlignment.start,children:[
        SizedBox(width:340,child:Column(crossAxisAlignment:CrossAxisAlignment.stretch,children:[
          if(system) CallbackShortcuts(bindings:{
            const SingleActivator(LogicalKeyboardKey.arrowRight):(){hideSystem();suggestionsFocus();},
            const SingleActivator(LogicalKeyboardKey.arrowDown):(){hideSystem();submit.requestFocus();},
            const SingleActivator(LogicalKeyboardKey.arrowUp):(){hideSystem();backNode.requestFocus();},
          },child:TextField(controller:inputController,focusNode:ime,onChanged:edit,onSubmitted:(_){hideSystem();finish();},textInputAction:TextInputAction.search,decoration:const InputDecoration(hintText:'片名 / 拼音 / 首字母')))
          else SizedBox(height:42,child:TvTile(autofocus:true,focusNode:top,onDirection:(k){
            if(k==LogicalKeyboardKey.arrowRight){suggestionsFocus();return KeyEventResult.handled;}
            if(k==LogicalKeyboardKey.arrowDown){(widget.nativeKeyboard?systemToggle:toggle).requestFocus();return KeyEventResult.handled;}
            if(k==LogicalKeyboardKey.arrowUp){backNode.requestFocus();return KeyEventResult.handled;}return KeyEventResult.ignored;
          },onPressed:(){if(widget.nativeKeyboard){showSystem();}else{setState(()=>keyboard=!keyboard);if(keyboard)WidgetsBinding.instance.addPostFrameCallback((_){if(mounted)keys.first.requestFocus();});}},child:Padding(padding:const EdgeInsets.all(8),child:Text(text.isEmpty?'输入片名 / 拼音 / 首字母':text,maxLines:1,overflow:TextOverflow.ellipsis)))),
          const SizedBox(height:6),Row(children:[
            if(!widget.nativeKeyboard) ...[Expanded(child:SizedBox(height:30,child:TvTile(focusNode:toggle,onDirection:rowDirection,onPressed:()=>setState(()=>keyboard=!keyboard),child:Center(child:Text(keyboard?'收起键盘':'字母键盘',style:UiStyle.searchMain))))),const SizedBox(width:6)],
            Expanded(child:SizedBox(height:30,child:TvTile(focusNode:systemToggle,onDirection:rowDirection,onPressed:(){inputController.text=text;setState((){system=true;keyboard=false;});WidgetsBinding.instance.addPostFrameCallback((_){if(mounted)ime.requestFocus();});},child:const Center(child:Text('系统键盘',style:TextStyle(fontSize:13)))))),const SizedBox(width:6),
            Expanded(child:SizedBox(height:30,child:TvTile(focusNode:submit,onDirection:rowDirection,onPressed:finish,child:const Center(child:Text('搜索',style:TextStyle(fontSize:13))))))]),
          const SizedBox(height:10),if(keyboard)LauncherSearchKeyboard(text:text,nodes:keys,onEdit:edit,onClose:(){setState(()=>keyboard=false);top.requestFocus();},onUp:toggle.requestFocus,onDown:submit.requestFocus,onRight:suggestionsFocus),
          if(unavailable)const Text('联想暂不可用，仍可搜索原文',style:TextStyle(color:Colors.white54,fontSize:12)),
        ])),const SizedBox(width:20),Expanded(child:Column(crossAxisAlignment:CrossAxisAlignment.stretch,children:[
          const Text('选择名称后搜索网盘资源',style:TextStyle(color:Colors.white54,fontSize:14)),const SizedBox(height:10),
          Expanded(child:ListView(children:[for(final name in names)Padding(padding:const EdgeInsets.only(bottom:8),child:TvTile(focusNode:suggestionNode(name),onDirection:(k){if(k==LogicalKeyboardKey.arrowLeft){top.requestFocus();return KeyEventResult.handled;}if(k==LogicalKeyboardKey.arrowUp && name==names.first){backNode.requestFocus();return KeyEventResult.handled;}return KeyEventResult.ignored;},onPressed:(){text=name;finish();},child:Padding(padding:const EdgeInsets.all(10),child:Text(name,style:UiStyle.searchMain))))]))
        ]))
      ]))
    ]))))));

  void edit(String value) {
    debounce?.cancel();
    token?.cancel();
    setState(() {
      text = value;
      names = [];
    });
    if (value.trim().isEmpty || !widget.suggestionEnabled) return;
    debounce = Timer(const Duration(milliseconds: 350), () async {
      final t = MetadataCancellation();
      token = t;
      try {
        final found = await provider.suggest(value, t);
        if (mounted && !t.cancelled && text == value)
          setState(() {
            names = found.take(20).toList();
            unavailable = false;
          });
      } catch (_) {
        if (mounted && !t.cancelled) setState(() => unavailable = true);
      }
    });
  }

  void finish() => Navigator.pop(context, text.trim());
  @override
  Widget build(BuildContext context) => widget.fullPage ? fullInput() : Dialog(
      child: SizedBox(
          width: 520,
          height: 525,
          child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    const Text('输入片名 / 拼音 / 首字母',
                        style: TextStyle(fontSize: 22)),
                    TvTile(
                        autofocus: true,
                        focusNode: top,
                        onPressed: () {},
                        child: Padding(
                            padding: const EdgeInsets.all(8),
                            child: Text(text.isEmpty ? '输入资源名称' : text))),
                    const SizedBox(height: 8),
                    LauncherSearchKeyboard(
                        text: text,
                        onEdit: edit,
                        onClose: finish,
                        onUp: top.requestFocus,
                        onDown: submit.requestFocus,
                        onRight: submit.requestFocus),
                    Expanded(
                        child: ListView(children: [
                      for (final name in names)
                        TvTile(
                            onPressed: () {
                              setState(() => text = name);
                              finish();
                            },
                            child: Padding(
                                padding: const EdgeInsets.all(7),
                                child: Text(name)))
                    ])),
                    if (unavailable)
                      const Text('联想暂不可用，仍可搜索原文',
                          style:
                              TextStyle(color: Colors.white54, fontSize: 12)),
                    Row(children: [
                      Expanded(
                          child: TvTile(
                              focusNode: submit,
                              onPressed: finish,
                              child: const Padding(
                                  padding: EdgeInsets.all(10),
                                  child: Center(child: Text('搜索'))))),
                      const SizedBox(width: 10),
                      Expanded(
                          child: TvTile(
                              onPressed: () => Navigator.pop(context),
                              child: const Padding(
                                  padding: EdgeInsets.all(10),
                                  child: Center(child: Text('取消')))))
                    ])
                  ]))));
  @override
  void dispose() {
    debounce?.cancel();
    token?.cancel();
    if (widget.suggestions == null) provider.dispose();
    if(widget.fullPage)WidgetsBinding.instance.removeObserver(this);
    ime.dispose();backNode.dispose();inputController.dispose();
    for(final n in keys)n.dispose();
    for(final n in suggestionNodes.values)n.dispose();
    top.dispose();
    submit.dispose();
    super.dispose();
  }
}
