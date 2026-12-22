import '../playback/local_range_proxy.dart';
import 'search_shell.dart';
import 'manual_archive_resources.dart';
import '../models/content_item.dart';
import '../playback/candidate_display_policy.dart';
import '../playback/context_qualification.dart';
import 'launcher_search_keyboard.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'navigation_row.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../playback/playback_controller.dart';
import '../playback/pansou.dart';
import '../playback/search_provider.dart';
import '../playback/resource.dart';
import '../playback/file_order.dart';
import 'tv_tile.dart';

class WebSearchPage extends StatefulWidget {
  final VoidCallback focusHeader, focusDock, showSettings;
  final ShareCandidate? initialShare;
  final ContentItem? archiveTarget;
  final Future<void> Function(ShareFile)? playVideo;
  final Future<void> Function(ShareFile,ResolvedMedia)? playPreparedVideo;
  final VoidCallback? onInputExit;
  final Future<List<ShareCandidate>> Function(String,Cancellation)? search;
  final Future<List<ShareFile>> Function(ShareCandidate,String,Cancellation)? listDirectory;
  const WebSearchPage(
      {super.key,
      required this.focusHeader,
      required this.focusDock,
      required this.showSettings,this.playVideo,this.playPreparedVideo,this.search,this.listDirectory,this.initialShare,this.onInputExit,this.archiveTarget});
  @override
  State<WebSearchPage> createState() => WebSearchPageState();
}

class WebSearchPageState extends State<WebSearchPage> {
  final _input = TextEditingController(),
      _searchFocus = FocusNode(debugLabel:'Web search action'),
      _first = FocusNode(debugLabel:'Web result 0'),
      _inputFocus = FocusNode(),
      _settingsFocus = FocusNode();
  final _resultNodes = <int, FocusNode>{};
  final _scroll = ScrollController();
  int _focusRequest = 0;
  Cancellation? _cancel;
  List<ShareCandidate> _shares = [];
  final _verification=<String,String>{};
  List<ShareFile>? _files;
  ShareCandidate? _share;
  final _parents = <String>['0'];
  FileOrder _order = FileOrder.smart;
  bool _loading = false;
  String? _error;
  @override
  void initState(){super.initState();if(widget.initialShare!=null) WidgetsBinding.instance.addPostFrameCallback((_) {if(mounted) _folder(widget.initialShare!,'0');});}
  bool _openingInput=false;
  Future<void> openInput() async {
    if(_openingInput || !mounted)return;_openingInput=true;
    try {
      final value=await Navigator.of(context).push<String>(MaterialPageRoute(builder:(_)=>ResourceSearchInput(fullPage:true,nativeKeyboard:false,initial:_input.text,suggestionEnabled:context.read<SharedPreferences?>()?.getBool('metadata.suggestion.enabled')??true)));
      if(!mounted)return;
      _inputFocus.requestFocus();
      if(value!=null && value.isNotEmpty){setState(()=>_input.text=value);_search();}else if(_shares.isEmpty && _files==null){widget.onInputExit?.call();}
    } finally {_openingInput=false;}
  }
  void focusNavigation() => _searchFocus.requestFocus();
  void focusContent() {
    if ((_files?.length ?? _shares.length) == 0) {
      _searchFocus.requestFocus();
      return;
    }
    _focusResult(0);
  }

  FocusNode _resultNode(int index) =>
      index == 0 ? _first : _resultNodes.putIfAbsent(index, () => FocusNode(debugLabel:'Web result $index'));
  void _focusResult(int index) {
    final count = _files?.length ?? _shares.length;
    if (index < 0 || index >= count) { _searchFocus.requestFocus(); return; }
    final request = ++_focusRequest;
    final node = _resultNode(index);
    if (_scroll.hasClients)
      _scroll
          .jumpTo((index * 76.0).clamp(0.0, _scroll.position.maxScrollExtent));
    if(node.context!=null){
      node.requestFocus();
    }else{
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && request == _focusRequest) {
          if (node.context != null) node.requestFocus();
          else _searchFocus.requestFocus();
        }
      });
      WidgetsBinding.instance.scheduleFrame();
    }
  }

  /// Returns false only at search root; its owner decides the previous screen.
  bool handleBack() {
    if (_files != null || _loading || _error != null) { _back(); return true; }
    return false;
  }

  void _rememberShare(ShareCandidate share) {
    final index=_shares.indexWhere((s)=>s.shareId==share.shareId);
    if(index<0) _shares.add(share);
    else if(share.password.isNotEmpty || _shares[index].password.isEmpty) _shares[index]=share;
  }
  Future<void> _search() async {
    if (_input.text.trim().isEmpty) return;
    _cancel?.cancel();
    final token = Cancellation();
    _cancel = token;
    setState(() {
      _loading = true;
      _error = null;
      _files = null;
      _shares = [];
      _verification.clear();
      _share = null;
      _parents
        ..clear()
        ..add('0');
    });
    final service = widget.search==null?context.read<PlaybackController>():null;
    final releaseForeground = service?.releases.beginForeground();
    try {
      final shares = widget.search!=null?await widget.search!(_input.text,token):(await service!.manualResourceSearch.collect(SearchQuery(_input.text),
          cancellation: token, enough: 48, exhaustive: true, liveOnly:true, discoveryTimeout:const Duration(seconds:65),
          onInspection:(r,state) {if(mounted && identical(_cancel,token))setState(()=>_verification[r.candidate.shareId]=state);},
          onDiscovered:(r) { if(mounted && identical(_cancel,token) && !token.cancelled) setState(() {_rememberShare(r.candidate);}); },
          onAccepted:(r) { if(mounted && identical(_cancel,token) && !token.cancelled) setState(() {_rememberShare(r.candidate);}); }, accept: (resource, inspection) async {
        final listing = await service.quark.listSerialDirectory(
            resource.candidate, '0', '', inspection, maxPages: 1);
        return listing.files.any((f) => f.directory || f.isVideo || RecoverableArchivePolicy.supported(f));
      })).map((r)=>r.candidate).toList();
      token.check();
      if (mounted && identical(_cancel, token)) {
        setState(() { for(final share in shares) { _rememberShare(share); } });
      }
    } catch (e) {
      if (mounted && !token.cancelled)
        setState(
            () => _error = e is PlaybackFailure ? e.message : '搜索失败，请稍后重试');
    } finally {
      releaseForeground?.call();
      if (mounted && identical(_cancel, token))
        setState(() => _loading = false);
    }
  }

  Future<void> _folder(ShareCandidate share, String parent,
      {bool push = false}) async {
    final service = widget.listDirectory==null?context.read<PlaybackController>():null;
    final releaseForeground = service?.releases.beginForeground();
    _cancel?.cancel();
    final token = Cancellation();
    _cancel = token;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final files = widget.listDirectory!=null?await widget.listDirectory!(share,parent,token):await service!.quark
          .listShare(share, parent: parent, cancellation: token);
      token.check();
      if (mounted && identical(_cancel, token))
        setState(() {
          if (_share?.shareId != share.shareId)
            _parents
              ..clear()
              ..add('0');
          if (push) _parents.add(parent);
          _share = share;
          _files = files;
        });
    } catch (e) {
      if (mounted && !token.cancelled)
        setState(() => _error = e is PlaybackFailure ? e.message : '文件夹暂时不可用');
    } finally {
      releaseForeground?.call();
      if (mounted && identical(_cancel, token))
        setState(() => _loading = false);
    }
  }

  Future<void> _open(ShareFile file) async {
    if (file.directory) {
      await _folder(file.share, file.id, push: true);
      return;
    }
    if (RecoverableArchivePolicy.supported(file)) {
      final years = ContextQualifier.years('${file.share.name}\n${file.path}');
      final target = widget.archiveTarget ?? ContentItem(id: 'manual-search:${_input.text.trim()}',
          title: _input.text.trim(), isTv: false, overview: '',
          date: years.length == 1 ? '${years.single}' : '');
      if (!RecoverableArchivePolicy.admit(target, file)) {
        setState(() => _error = '压缩包影视身份不足，请使用准确片名搜索后选择');
        return;
      }
      await showManualArchive(context, context.read<PlaybackController>(), target, file,playFile:widget.playPreparedVideo);
      return;
    }
    if (!file.isVideo) return;
    try {
      if(widget.playVideo!=null){await widget.playVideo!(file);}else{await context.read<PlaybackController>().play(file);}
    } catch (e) {
      if (mounted)
        setState(
            () => _error = e is PlaybackFailure ? e.message : '播放失败，请选择其他文件');
    }
  }

  void _back() {
    _cancel?.cancel();
    if (_parents.length > 1) {
      _parents.removeLast();
      _folder(_share!, _parents.last);
    } else {
      setState(() {
        _loading = false;
        _error = null;
        _files = null;
        _share = null;
      });
      _searchFocus.requestFocus();
    }
  }

  @override
  Widget build(BuildContext context) {
    final files = _files == null ? null : sortFiles(_files!, _order);
    return SearchShell(child:Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      NavigationRow(
          onUp: widget.focusHeader,
          onDown: focusContent,
          child: Row(children: [
            Expanded(child:TvTile(key:const ValueKey('web-search-input'),focusNode:_inputFocus,
              onDirection:(key){
                if(key==LogicalKeyboardKey.arrowUp){widget.focusHeader();return KeyEventResult.handled;}
                if(key==LogicalKeyboardKey.arrowDown){focusContent();return KeyEventResult.handled;}
                if(key==LogicalKeyboardKey.arrowRight){_searchFocus.requestFocus();return KeyEventResult.handled;}
                return KeyEventResult.ignored;
              },onPressed:openInput,child:Padding(padding:const EdgeInsets.all(12),child:Text(_input.text.isEmpty?'输入片名 / 拼音 / 首字母':_input.text)))),
            const SizedBox(width: 12),
            TvTile(
                focusNode: _searchFocus,
                onPressed: _search,
                onDirection: (key) {
                  if (key == LogicalKeyboardKey.arrowLeft) {
                    _inputFocus.requestFocus();
                    return KeyEventResult.handled;
                  }
                  if (key == LogicalKeyboardKey.arrowDown &&
                      (files?.length ?? _shares.length) == 0) {
                    widget.focusDock();
                    return KeyEventResult.handled;
                  }
                  return KeyEventResult.ignored;
                },
                child: const Padding(
                    padding: EdgeInsets.all(12), child: Text('搜索'))),
            const SizedBox(width: 8),
            TvTile(
                focusNode: _settingsFocus,
                onPressed: widget.showSettings,
                onDirection: (key) {
                  if (key == LogicalKeyboardKey.arrowDown &&
                      (files?.length ?? _shares.length) == 0) {
                    widget.focusDock();
                    return KeyEventResult.handled;
                  }
                  return KeyEventResult.ignored;
                },
                child: const Padding(
                    padding: EdgeInsets.all(12),
                    child: Icon(Icons.settings_outlined))),
          ])),
      if (files != null)
        Row(children: [
          TextButton(onPressed: _back, child: const Text('上一级')),
          const Spacer(),
          for (final order in FileOrder.values)
            TextButton(
                onPressed: () => setState(() => _order = order),
                child: Text(['智能顺序', '最新在前', '最旧在前', '文件大小'][order.index]))
        ]),
      if (_loading)
        const Padding(padding: EdgeInsets.all(12), child: Text('正在查找…')),
      if (_error != null)
        Padding(
            padding: const EdgeInsets.all(12),
            child: Text(_error!,
                style: const TextStyle(color: Colors.orangeAccent))),
      Expanded(
          child: ListView.builder(
              controller: _scroll,
              itemExtent: 76,
              itemCount: files?.length ?? _shares.length,
              itemBuilder: (context, index) {
                final file = files?[index];
                return Padding(
                    padding: const EdgeInsets.symmetric(vertical: 5),
                    child: TvTile(
                        key: ValueKey(file?.identity.id ?? _shares[index].shareId),
                        ensureVisible: false,
                        focusNode: _resultNode(index),
                        onDirection: (key) {
                          if (key == LogicalKeyboardKey.arrowUp) {
                            if (index == 0)
                              _searchFocus.requestFocus();
                            else
                              _focusResult(index - 1);
                            return KeyEventResult.handled;
                          }
                          if (key == LogicalKeyboardKey.arrowDown) {
                            if (index + 1 >= (files?.length ?? _shares.length))
                              widget.focusDock();
                            else
                              _focusResult(index + 1);
                            return KeyEventResult.handled;
                          }
                          return KeyEventResult.ignored;
                        },
                        onPressed: () => file == null
                            ? _folder(_shares[index], '0')
                            : _open(file),
                        onLongPress: file!=null && RecoverableArchivePolicy.supported(file) ? () async {
                          if(await showArchiveActionMenu(context) && mounted) await _open(file);
                        } : null,
                        child: Padding(
                            padding: const EdgeInsets.all(14),
                            child: Row(children: [
                              Icon(file?.directory == true
                                  ? Icons.folder_outlined
                                  : Icons.insert_drive_file_outlined),
                              const SizedBox(width: 12),
                              Expanded(
                                  child: Text(file == null ? '${_shares[index].name} · ${switch(_verification[_shares[index].shareId]){'VALID'=>'目录已核实','INVALID'=>'明确失效','TEMPORARY'=>'临时连接失败',_=>'待核实 · 可选择后继续检查'}}' : '${RecoverableArchivePolicy.supported(file) ? '需解压 · ' : ''}${file.name}',
                                      maxLines: 2,
                                      overflow: TextOverflow.ellipsis)),
                              if (file != null &&
                                  !file.directory &&
                                  file.size > 0)
                                Text(
                                    '${(file.size / 1024 / 1024).toStringAsFixed(0)} MB',
                                    style:
                                        const TextStyle(color: Colors.white54)),
                            ]))));
              })),
    ]));
  }

  @override
  void dispose() {
    _cancel?.cancel();
    _input.dispose();
    _searchFocus.dispose();
    _first.dispose();
    _inputFocus.dispose();
    _settingsFocus.dispose();
    _scroll.dispose();
    for (final node in _resultNodes.values) {
      node.dispose();
    }
    super.dispose();
  }
}
