import 'preparation_progress.dart';
import 'dart:convert';
import 'package:flutter/foundation.dart' show setEquals;
import 'package:flutter/services.dart';
import '../providers/variety_youtube.dart';
import 'dart:async';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import '../providers/discovery_service.dart';
import '../playback/variety_catalogue.dart';
import '../playback/search_trace.dart';
import '../playback/resource.dart';
import '../playback/smart_preparation.dart';
import '../playback/smart_preparation_service.dart';
import 'tv_tile.dart';

class VarietyCatalogue extends StatefulWidget {
  final SmartPreparationService owner;
  final Future<void> Function(String) play;
  /// After a programme ended: the one to open next, or a message why not.
  final Future<(String?, String)> Function(String)? nextAfter;
  final Future<void> Function(String) details;
  final VoidCallback moreResources;
  final VoidCallback? library;
  final FocusNode? above, primary, moreFocus, libraryFocus;
  final VarietyYouTube Function()? youtubeFactory;
  const VarietyCatalogue(
      {super.key,
      required this.owner,
      required this.play,
      this.nextAfter,
      required this.details,
      required this.moreResources,
      this.library,
      this.youtubeFactory,
      this.above,
      this.primary,
      this.moreFocus,
      this.libraryFocus});
  @override
  State<VarietyCatalogue> createState() => _VarietyState();
}

class _VarietyState extends State<VarietyCatalogue> with WidgetsBindingObserver {
  bool _more = false, _busy = false;
  String _busyLabel = '';
  Map<String, String> _labels = const {};
  DateTime _busySince = DateTime.now();
  /// The programme the page opens on: see [SmartPreparationService.varietyCurrentSlot],
  /// else the first. Takes focus once, from the button row only.
  final _entryFocus = FocusNode(debugLabel: 'Variety entry programme');
  bool _entryFocused = false, _hasEntry = false;
  String? _entrySlot;
  final _opened = Stopwatch()..start();
  /// The page first focuses the button row (possibly after this widget's own
  /// first frame); move that once to the entry programme. A key pressed by
  /// the user on the page before the programmes exist is respected: the move
  /// only happens within the first seconds and only from the first button.
  bool _userKey = false;
  bool _keySeen(KeyEvent e) {
    // OK pressed while the list is still empty is impatience, not a choice of where to be.
    final ok = e.logicalKey == LogicalKeyboardKey.select || e.logicalKey == LogicalKeyboardKey.enter;
    if (e is KeyDownEvent && (_hasEntry || !ok)) _userKey = true;
    return false;
  }
  void _toEntry() {
    if (_entryFocused || !_hasEntry || !mounted || _entryFocus.context == null) return;
    // Once the user pressed a key on this page, focus is theirs.
    if (_userKey) { _entryFocused = true; return; }
    final current = FocusManager.instance.primaryFocus;
    if (current != widget.primary && current != null && current.context != null) return;
    if (_opened.elapsed > const Duration(seconds: 20)) { _entryFocused = true; return; }
    _entryFocused = true;
    _entryFocus.requestFocus();
  }
  void _primaryFocusChanged() {
    if (widget.primary?.hasFocus == true) WidgetsBinding.instance.addPostFrameCallback((_) => _toEntry());
  }
  VarietyYouTube? _youtubeSource;
  bool _visible = false, _readForeground=true;
  int _youtubeEpoch = 0;
  Future<void>? _youtubeWork;
  Timer? _catalogueRetry;
  final _dialogLeases = <Object, SmartPreparationService>{};

  void _releaseDialogLeases() {
    for (final entry in _dialogLeases.entries) {
      entry.value.pageDiscovery.detach(entry.key);
    }
    _dialogLeases.clear();
  }

  Future<T> _withDiscoveryLease<T>(Future<T> Function() open) async {
    final owner = widget.owner;
    final lease = Object();
    if (_readForeground) {
      owner.pageDiscovery.attach(lease);
      _dialogLeases[lease] = owner;
    }
    try {
      return await open();
    } finally {
      // Give the detail route its lease back before removing the dialog lease.
      await WidgetsBinding.instance.endOfFrame;
      _dialogLeases.remove(lease)?.pageDiscovery.detach(lease);
    }
  }

  String _quarkStatus(SmartPreparationService owner, String slot) {
    if (owner.selectedMedia.containsKey(slot)) return '夸克：已准备，可核验播放';
    if (owner.choices.containsKey(slot)) return '夸克：已发现，尚未准备';
    if (owner.discovering) return '夸克：搜索中';
    if (owner.pageDiscovery.wasCancelled) return '夸克：探查已取消';
    if (owner.discoveryFailure != null) return '夸克：探查失败';
    if (owner.pageDiscovery.finished && !owner.discoveryComplete) return '夸克：探查未完成';
    if (owner.pageDiscovery.finished || owner.checked != null) return '夸克：本次尚未发现对应节目';
    return '夸克：尚未搜索';
  }
  Stopwatch? _youtubeClock;
  List<VarietyVideo> _youtube = [];
  String _youtubeStatus = '探查官方YouTube节目中';
  String _error = '';
  /// The programme [_error] says is not ready yet.
  String? _ahead;
  DateTime? _lastMeasure;
  int _measuredCount = -1, _projectionRevision=-1;
  SmartPreparationService? _projectionOwner;
  List<VarietyVideo>? _projectionYoutube;
  bool? _projectionMore;
  Set<String> _projectionFailed={};
  Map<String,String> _airLabels=const {};
  Map<String,String>? _projectionAir;
  String? _airFor;
  final _parsedCache=<String,VarietyEpisode>{};
  Map<String,List<String>> _groupsCache={};
  List<String> _visibleCache=[];

  String get _key =>
      'variety.catalogue.more.v1:${widget.owner.store.profile}:${widget.owner.target.key}';
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    widget.primary?.addListener(_primaryFocusChanged);
    HardwareKeyboard.instance.addHandler(_keySeen);
    _more = widget.owner.service.preferences.getBool(_key) ?? false;

  }

  @override void didChangeDependencies() {
    super.didChangeDependencies();
    _syncVisibility();
  }
  @override void didChangeAppLifecycleState(AppLifecycleState state) {
    _readForeground=state==AppLifecycleState.resumed;
    if (!_readForeground) _releaseDialogLeases();
    if(mounted)_syncVisibility();
  }
  void _syncVisibility() {
    final visible = _readForeground && (ModalRoute.of(context)?.isCurrent ?? true);
    if (visible == _visible) return;
    _visible = visible;
    if (visible) {
      widget.owner.attachView(this);
      unawaited(_discover());
      unawaited(_discoverYoutube());
      unawaited(_loadAirDates());
    } else {
      _endWait(false);
      widget.owner.detachView(this);
      _catalogueRetry?.cancel();
      _stopYoutube();
    }
  }
  void _stopYoutube() {
    _youtubeEpoch++;
    _youtubeSource?.dispose();
    _youtubeSource = null;
    _youtubeWork = null;
    _youtubeClock = null;
  }
  @override void didUpdateWidget(VarietyCatalogue old) {
    super.didUpdateWidget(old);
    if (!identical(old.owner,widget.owner)) {
      _releaseDialogLeases();
      old.owner.detachView(this);
      _endWait(false);
      _catalogueRetry?.cancel();
      _stopYoutube();_youtube=[];_airLabels=const {};_airFor=null;
      _more = widget.owner.service.preferences.getBool(_key) ?? false;
      if (_visible) {widget.owner.attachView(this);unawaited(_discover());unawaited(_discoverYoutube());unawaited(_loadAirDates());}
    }
  }
  /// One status line: an error or the current preparation step first, then
  /// the catalogue state and the official YouTube state.
  String _statusLine(SmartPreparationService owner, bool available, bool empty) {
    if (_error.startsWith('下一期还没有准备好') && _ahead != null && widget.owner.selectedMedia.containsKey(_ahead)) {
      return '下一期已准备好，按确定播放';
    }
    if (_error.isNotEmpty) return _error;
    if (_busy) return '正在准备${_busyLabel.isEmpty ? '' : '“$_busyLabel”'}${owner.phase.isEmpty ? '' : '：${owner.phase}'}，好了自动播放';
    if (_waitingFor != null) return '夸克还在查找这一期，找到后自动播放；长按可直接选 YouTube';
    final parts = <String>[
      if (owner.discovering) available ? '节目目录可用 · 夸克仍在探查' : '节目目录探查中'
      else if (owner.checked != null && available) empty ? '节目目录已探查完' : '节目目录可用'
      else if (owner.discoveryFailure != null && !available) owner.discoveryFailure!
      else if (owner.checked != null && !available) owner.discoveryComplete ? '未找到可用资源' : '节目目录探查暂未完成，请重试',
      _youtubeStatus,
    ];
    return parts.join(' · ');
  }

  /// TMDB per-programme air dates, used to place date-named files.
  Future<void> _loadAirDates() async {
    final owner=widget.owner;
    unawaited(owner.refreshSavedCopies().catchError((Object _){}));
    if(_airFor==owner.target.key)return;
    _airFor=owner.target.key;
    DiscoveryService? discovery;
    try{discovery=context.read<DiscoveryService>();}catch(_){searchTrace('varietyAirDates',{'skip':'no_service'});return;}
    final labels=await discovery.varietyAirLabels(owner.target);
    if(!mounted || !identical(owner,widget.owner) || labels.isEmpty)return;
    setState(()=>_airLabels=labels);
  }
  Future<void> _discoverYoutube({bool force = false}) {
    if (!_visible) return Future.value();
    if (_youtubeWork!=null) return _youtubeWork!;
    late final Future<void> current;
    _youtubeClock = Stopwatch()..start();
    current = _readYoutube(force).whenComplete(() {
      if (!identical(_youtubeWork, current)) return;
      _youtubeWork = null;
      _youtubeClock = null;
      if (mounted && _visible) setState(() {});
    });
    _youtubeWork=current;
    return current;
  }
  Future<void> _readYoutube(bool force) async {
    final epoch=++_youtubeEpoch, owner=widget.owner;
    final source=_youtubeSource ??= widget.youtubeFactory?.call() ?? VarietyYouTube();
    try {
      final saved=await source.cached(owner.target);
      if (!mounted || !_visible || epoch!=_youtubeEpoch || !identical(owner,widget.owner)) return;
      if (saved.isNotEmpty) setState(()=>_youtube=saved);
      final rows=await source.discover(owner.target,force:force);
      if (mounted && _visible && epoch==_youtubeEpoch && identical(owner,widget.owner)) setState(() {
        _youtube=rows;_youtubeStatus=source.status;
      });
    } catch (_) { /* Cancellation never publishes a stale page result. */ }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _releaseDialogLeases();
    _catalogueRetry?.cancel();
    widget.owner.detachView(this);
    _stopYoutube();
    widget.primary?.removeListener(_primaryFocusChanged);
    HardwareKeyboard.instance.removeHandler(_keySeen);
    _entryFocus.dispose();
    _endWait(false);
    super.dispose();
  }

  // v2: v1 recorded every YouTube open as a choice; only explicit choices count now.
  String _sourceKey(String group) => 'variety.source.v2:${jsonEncode([
    widget.owner.store.profile,widget.owner.target.key,widget.owner.account,group])}';
  String? _sourceChoice(String group) => widget.owner.service.preferences.getString(_sourceKey(group));
  Future<void> _saveSource(String group,String value) async {
    if(!await widget.owner.service.preferences.setString(_sourceKey(group),value))
      throw StateError('Source preference persistence failed');
    if(mounted)setState((){});
  }
  Future<void> _openYoutube(VarietyVideo video,{String? group,bool remember=true}) async {
    _releaseDialogLeases();
    final owner=widget.owner;
    try {
      final target = await const MethodChannel('ltv/content')
          .invokeMethod<String>('openYouTubeContent', {'videoId': video.id});
      if (target == 'opened') {if(!mounted || !identical(owner,widget.owner) || !remember)return;await _saveSource(group??video.episode.key,'youtube:${video.id}');return;}
    } catch (_) {}
    if (mounted) setState(() => _error = 'YouTube暂时无法打开，可长按选择夸克；没有伪造外部播放进度');
  }

  static String _copyText(SmartCandidate c, String? name) {
    final r = c.resolution, minutes = (c.seconds / 60).round();
    return [
      r >= 3000 ? '4K' : r >= 1800 ? '1080p' : r > 0 ? '720p 或更低' : '清晰度未知',
      '${(c.bytes / 1073741824).toStringAsFixed(2)} GB',
      if (minutes > 0) '$minutes 分钟',
      if (c.zip) '压缩包',
      name ?? c.label.split('/').last,
    ].join(' · ');
  }

  /// The Quark copies of a programme, the one that plays first; copies of the
  /// same file appear once.
  List<(String, SmartCandidate)> _copies(String group) {
    final owner = widget.owner, seen = <(String, int)>{};
    final out = <(String, SmartCandidate)>[], members = _groupsCache[group] ?? [group];
    final lead = _representative(group);
    for (final slot in [lead, ...members.where((k) => k != lead)]) {
      final choice = owner.choices[slot];
      if (choice == null) continue;
      final input = owner.selectedMedia.containsKey(slot) ? owner.plan?.inputs[slot] : null;
      final rows = [choice.selected, ...choice.backups];
      for (final c in [...rows.where((c) => c.file == input), ...rows.where((c) => c.file != input)]) {
        if (c.usable && seen.add((owner.files[c.file]?.name ?? c.label, c.bytes))) out.add((slot, c));
      }
    }
    return out;
  }

  static const _copiesShown = 8;

  /// Every source of a programme: Quark's main and backup copies, each of which
  /// can be picked, then official YouTube as the last resort.
  Future<void> _sourceDetails(String group) async {
    final owner = widget.owner;
    final slots = _groupsCache[group] ?? [group];
    final videos = _youtube.where((v) => slots.contains(v.episode.key)).toList();
    final slot = _representative(group);
    await _withDiscoveryLease(() => showDialog<void>(
        context: context,
        builder: (ctx) => AnimatedBuilder(animation: owner, builder: (_, __) {
          if (!mounted || !identical(widget.owner, owner)) return const AlertDialog(content: Text('节目已切换'));
          final copies = _copies(group), youtube = _sourceChoice(group)?.startsWith('youtube:') == true;
          final quarkSlot = copies.isEmpty ? slot : copies.first.$1;
          Widget line(String text) => Padding(
              padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 4), child: Text(text));
          return SimpleDialog(title: const Text('节目来源详情'), children: [
            line(youtube ? '当前使用：YouTube（手动选择）' : '默认使用夸克，夸克都不行时才用 YouTube'),
            line(_quarkStatus(owner, quarkSlot)),
            for (final (i, (key, c)) in copies.take(_copiesShown).indexed)
              SimpleDialogOption(
                  onPressed: () {
                    Navigator.pop(ctx);
                    _open(key, group: group, copy: c.file);
                  },
                  child: Text('${i == 0 ? '夸克主源' : '夸克备用$i'}'
                      '${owner.selectedMedia.containsKey(key) && owner.plan?.inputs[key] == c.file ? '（已准备）' : ''}'
                      '${owner.varietyCopyBad(key, c) ? '（已失效或损坏）' : ''}'
                      ' · ${_copyText(c, owner.files[c.file]?.name)}',
                      maxLines: 2, overflow: TextOverflow.ellipsis)),
            if (copies.isNotEmpty)
              SimpleDialogOption(
                  onPressed: () {
                    Navigator.pop(ctx);
                    _withDiscoveryLease(() => widget.details(quarkSlot));
                  },
                  child: Text(copies.length > _copiesShown
                      ? '查看全部夸克来源（共${copies.length}个，只读）' : '查看夸克资源详情（只读）')),
            for (final video in videos)
              SimpleDialogOption(
                  onPressed: () {
                    Navigator.pop(ctx);
                    _openYoutube(video, group: group);
                  },
                  child: Text('使用YouTube来源（最后的备用） · ${video.seconds ~/ 60} 分钟 · ${video.title}',
                      maxLines: 2, overflow: TextOverflow.ellipsis)),
            SimpleDialogOption(onPressed: () => Navigator.pop(ctx), child: const Text('返回')),
          ]);
        })));
  }

  Future<void> _discover({bool force=false, bool allowDeferred=true}) async {
    _quarkRuns++;
    try {
      await _discoverQuark(force: force, allowDeferred: allowDeferred);
    } finally {
      _quarkRuns--;
      _quarkChanged();
    }
  }

  // Quark is still being read: saved results, or a search of this page.
  int _quarkRuns = 0;
  bool get _quarkSearching => _quarkRuns > 0 || widget.owner.discovering;
  // The programme pressed while Quark was still searching.
  String? _waitingFor;
  Completer<bool>? _waiting;
  late String Function(String) _representative;

  void _quarkChanged() {
    if (_waiting == null || !mounted) return;
    setState(() {});
    // The programme list is matched while building.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_waiting == null) return;
      if (!_quarkSearching || _onQuark(_waitingFor!)) _endWait(true);
    });
  }

  void _endWait(bool finished) {
    final waiting = _waiting;
    _waiting = null;
    _waitingFor = null;
    if (waiting != null && !waiting.isCompleted) waiting.complete(finished);
  }

  bool _onQuark(String group) =>
      _groupsCache[group]?.any(widget.owner.choices.containsKey) == true;

  /// Until the search has [group] or ends. False when the viewer moved on.
  Future<bool> _waitForQuark(String group) async {
    _endWait(false);
    final waiting = Completer<bool>(), owner = widget.owner;
    setState(() {
      _error = '';
      _waiting = waiting;
      _waitingFor = group;
    });
    owner.addListener(_quarkChanged);
    _quarkChanged();
    try {
      return await waiting.future && mounted && _visible && identical(owner, widget.owner);
    } finally {
      owner.removeListener(_quarkChanged);
      if (mounted) setState(() {});
    }
  }

  /// Plays [key] from Quark. YouTube only opens when the viewer chose it, or
  /// when Quark was searched to the end and has no copy that works.
  Future<void> _press(String key) async {
    final owner = widget.owner;
    VarietyVideo? official(String actual) => [actual, ...?_groupsCache[key]]
        .map((k) => _youtube.where((v) => v.episode.key == k).lastOrNull)
        .whereType<VarietyVideo>().firstOrNull;
    final chosen = _sourceChoice(key)?.startsWith('youtube:') == true;
    bool quark(String actual) => owner.choices.containsKey(actual) &&
        !(chosen && _youtube.any((v) => v.episode.key == actual));
    var actual = _representative(key);
    searchTrace('varietyTile',{'group':key,'actual':actual,'members':_groupsCache[key]?.length,'quark':owner.choices.containsKey(actual),'searching':_quarkSearching,'state':owner.plan?.tasks[actual],'saved':owner.savedCopySlots.contains(actual),'explicit':_sourceChoice(key)?.split(':').first,'youtube':official(actual)!=null,'memberStates':[for(final m in _groupsCache[key]??const <String>[]) owner.plan?.tasks[m] ?? (owner.choices.containsKey(m)?'quark':'yt')]});
    for(final m in _groupsCache[key]??const <String>[])searchTrace('varietyCandidates',{'slot':m,'copies':owner.debugSlotCandidates(m)});
    if (!quark(actual) && !chosen && official(actual) != null) {
      // A search that was cut short or failed says nothing about this programme.
      if (!_quarkSearching && (owner.pageDiscovery.wasCancelled || owner.discoveryFailure != null)) {
        unawaited(_discover(force: true));
      }
      if (_quarkSearching) {
        if (!await _waitForQuark(key)) return;
        actual = _representative(key);
      }
    }
    final youtube = official(actual);
    if (quark(actual)) {
      final played = await _open(actual, group: key);
      // Quark failed (not cancelled): fall back to official YouTube without
      // remembering it, so the next press tries Quark again.
      if (played == false && youtube != null && mounted && identical(owner, widget.owner)) {
        await _openYoutube(youtube, group: key, remember: false);
        if (mounted && _error.isEmpty) setState(() => _error = '夸克这一期暂不可用，已改用官方YouTube');
      }
    } else if (youtube == null) {
      await _open(actual, group: key);
    } else {
      if (!chosen) {
        setState(() => _error = owner.discoveryFailure != null
            ? '夸克这次没有查成，改用官方YouTube'
            : owner.discoveryComplete ? '夸克没有找到这一期，改用官方YouTube'
            : '夸克的部分来源没有查成，暂时没找到这一期，改用官方YouTube');
        // Long enough to read before the other app covers it.
        await Future<void>.delayed(const Duration(milliseconds: 1500));
        if (!mounted || !_visible || !identical(owner, widget.owner)) return;
      }
      await _openYoutube(youtube, group: key, remember: false);
    }
  }

  Future<void> _discoverQuark({required bool force, required bool allowDeferred}) async {
    final owner = widget.owner;
    _catalogueRetry?.cancel();
    try {
      await owner.restore();
      if (!mounted || !_visible || !identical(owner, widget.owner)) return;
      if (force || owner.discoveryDue) {
        await owner.discover(owner: this);
      } else if (allowDeferred && owner.choices.isEmpty && !owner.discovering &&
          owner.checked != null) {
        final remaining = const Duration(minutes: 2) -
            DateTime.now().difference(owner.checked!);
        if (remaining > Duration.zero) {
          _catalogueRetry = Timer(remaining, () {
            if (mounted && _visible && identical(owner, widget.owner)) {
              unawaited(_discover(allowDeferred: false));
            }
          });
        }
      }
    } catch (_) {
      if (mounted && _visible && identical(owner,widget.owner)) setState(() => _error = '节目目录探查暂未完成，保留已有内容');
    }
  }

  VarietyEpisode _episode(SmartChoice c) =>
      VarietyEpisode.parse(widget.owner.files[c.selected.file]?.name ??
          c.selected.label.split('/').last, title: widget.owner.target.title);
  /// Opens [slot]; after one played to its end, the next main programme.
  /// [copy] plays exactly that Quark copy, as picked in the source list.
  Future<bool?> _open(String slot,{String? group, String? copy}) async {
    final opened = await _openOne(slot, group: group, copy: copy);
    if (opened != true || widget.nextAfter == null) return opened;
    for (String? current = slot; current != null && mounted;) {
      final (next, message) = await widget.nextAfter!(current);
      if (!mounted) break;
      if (message.isNotEmpty) {
        setState(() => _error = message);
        // OK now goes on with what comes next, not back to the finished one.
        final ahead = _ahead = widget.owner.varietyNextSlot(current);
        if (ahead != null) _follow(ahead);
      }
      if (next != null) _follow(next);
      current = next != null && await _openOne(next) == true ? next : null;
    }
    return opened;
  }
  /// The next programme plays by itself: the page comes back on that one, so
  /// OK goes on with it instead of starting the finished one again.
  void _follow(String slot) {
    setState(() { _entryFocused = true; _entrySlot = slot; });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _entryFocus.context == null) return;
      _entryFocus.requestFocus();
      // The way the viewer came is over: going back along it could end on this
      // very programme, and that key press would do nothing.
      final scope = _entryFocus.nearestScope;
      if (scope != null) FocusTraversalGroup.maybeOf(_entryFocus.context!)?.invalidateScopeData(scope);
    });
  }
  static const _unanswered = {'TIMEOUT', 'NETWORK_FAILED', 'NETWORK_TIMEOUT', 'RATE_LIMITED'};
  /// true: playing; false: Quark failed; null: busy, cancelled, switched, or Quark did not answer.
  Future<bool?> _openOne(String slot,{String? group, String? copy}) async {
    _releaseDialogLeases();
    if (_busy) return null;
    final owner=widget.owner;
    setState(() {
      _busy = true;
      _busyLabel = _labels[group ?? slot] ?? _labels[slot] ?? '';
      _busySince = DateTime.now();
      _error = '';
    });
    try {
      final choice = owner.choices[slot];
      final wanted = copy == null ? choice?.selected
          : choice == null ? null : [choice.selected, ...choice.backups].where((c) => c.file == copy).firstOrNull;
      if (choice != null && wanted != null &&
          wanted.zip &&
          (!_episode(choice).known ||
              RegExp(r'全集|合集|整季')
                  .hasMatch(wanted.label.split('/').last))) {
        final approved = await showDialog<bool>(
            context: context,
            builder: (ctx) => AlertDialog(
                    title: const Text('无法确认ZIP只含当前节目'),
                    content:
                        const Text('夸克云端会解压整个压缩包，可能产生其他节目文件；不会继续准备其他ZIP。是否继续？'),
                    actions: [
                      TextButton(
                          autofocus: true,
                          onPressed: () => Navigator.pop(ctx, false),
                          child: const Text('取消')),
                      TextButton(
                          onPressed: () => Navigator.pop(ctx, true),
                          child: const Text('继续当前压缩包'))
                    ]));
        if (!mounted || approved != true) return null;
      }
      final account=await owner.service.quark.workspaceAccount();
      if(!mounted || !identical(owner,widget.owner))return null;
      if (copy != null) {
        final ok = await owner.useVarietyCopy(slot, copy);
        if (!mounted || !identical(owner, widget.owner)) return null;
        if (!ok) {
          // Picked by hand: say so and let the viewer pick again.
          setState(() => _error = owner.error.isNotEmpty ? owner.error : '这个来源没有准备成功，请换一个');
          return null;
        }
      }
      else if(!owner.selectedMedia.containsKey(slot) || account==null || account!=owner.account || owner.varietyUpgrade(slot))
        await owner.prepare(slot: slot);
      final activeAccount=await owner.service.quark.workspaceAccount();
      if(!mounted || !identical(owner,widget.owner))return null;
      if(activeAccount==null || activeAccount!=owner.account){setState(()=>_error='账号已变化，请重新登录并选择资源');return null;}
      if (mounted && identical(owner,widget.owner) && owner.selectedMedia.containsKey(slot)) {
        // selectedMedia is published only after readiness and durable binding commit.
        await _saveSource(group??slot,'quark:$slot');
        return mounted ? await _playPrepared(owner,slot) : true;
      }
      else if (mounted && identical(owner,widget.owner))
        setState(() => _error = owner.error.isNotEmpty
            ? owner.error
            : '该节目尚未准备成功，可稍后重试');
      return false;
    } catch (e) {
      // A request Quark left unanswered says nothing about this programme: it is
      // tried again there, never swapped for YouTube.
      if (e is PlaybackFailure && _unanswered.contains(e.kind)) {
        if (mounted && identical(owner,widget.owner)) setState(() => _error = '夸克暂时没有回应，请再按一次确定重试');
        return null;
      }
      if (mounted && identical(owner,widget.owner)) setState(() => _error = e is PlaybackFailure
          ? e.message : '该节目准备暂未完成，未启动其他期数');
      return false;
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  /// A prepared copy whose owned file was deleted, or that breaks off while
  /// playing, moves this programme alone to another copy. False when no Quark
  /// copy is left that plays.
  Future<bool> _playPrepared(SmartPreparationService owner,String slot) async {
    bool gone() => !mounted || !identical(owner, widget.owner);
    for (var moves = 0;; moves++) {
      try {
        await widget.play(slot);
        return true;
      } on PlaybackFailure catch (e) {
        final broken = e.kind == 'MEDIA_BROKEN';
        if ((!broken && !const ['RESOURCE_GONE','LINK_BAD'].contains(e.kind)) || gone()) rethrow;
        if (moves > SmartPreparationService.varietyBrokenLimit || (!broken && moves > 0)) return false;
        setState(() => _error = broken ? '这个文件放不了（文件坏了，或这台设备不支持它的格式），正在换下一个夸克来源'
            : '已准备的夸克文件已失效，正在自动尝试本期备用来源');
        // The page is only back a moment after the player has closed.
        for (var i = 0; i < 50 && !_visible && !gone(); i++) {
          await Future<void>.delayed(const Duration(milliseconds: 100));
        }
        if (gone()) return true;
        if (broken) {
          final next = await owner.replaceBrokenVariety(slot);
          if (gone()) return true;
          if (next == null) {
            setState(() => _error = '这个文件放不了，这一期没有其他能用的夸克来源');
            return false;
          }
          owner.service.playerNotice = '上一个文件放不了，已换成 ${_copyText(next, owner.files[next.file]?.name)}';
        } else if (!await owner.recoverUnavailableVariety(slot)) {
          if (!gone()) setState(() => _error = owner.error.isNotEmpty
              ? owner.error : '已准备的夸克文件已失效，本期暂无可自动替换的备用来源');
          return true;
        }
        if (gone()) return true;
        setState(() => _error = '');
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final buildClock=Stopwatch()..start();
    final owner = widget.owner;
    final allKeys = {
      ...owner.choices.keys,
      ..._youtube.map((v) => v.episode.key)
    };
    final preferred = {for (final v in _youtube) v.episode.key: v};
    final changed=!identical(_projectionOwner,owner)||_projectionRevision!=owner.catalogueRevision||
      !identical(_projectionYoutube,_youtube)||!identical(_projectionAir,_airLabels);
    if(changed)_parsedCache.clear();
    final parsed=_parsedCache;
    VarietyEpisode episode(String key) => parsed.putIfAbsent(key,()=>
        VarietyEpisode.dated(preferred[key]?.episode ?? _episode(owner.choices[key]!),_airLabels));
    if(changed){_groupsCache=VarietyEpisode.groups(allKeys,episode);searchTrace('catalogueProjection',{'work':searchShareKey(owner.target.key),'revision':owner.catalogueRevision,'records':allKeys.length,'computeUs':buildClock.elapsedMicroseconds});}
    final groups=_groupsCache;
    final directoryAvailable = owner.selectedMedia.isNotEmpty || _youtube.isNotEmpty ||
        owner.choices.values.any((choice) => choice.selected.usable);
    String representative(String group) {
      final members=groups[group]!;
      final selected=_sourceChoice(group);
      if(selected?.startsWith('quark:')==true && members.contains(selected!.substring(6)) && owner.choices.containsKey(selected.substring(6)))return selected.substring(6);
      if(selected?.startsWith('youtube:')==true){
        final key=members.where((k)=>preferred[k]?.id==selected!.substring(8)).firstOrNull;
        if(key!=null)return key;
      }
      // Quark is the default source; official YouTube is the fallback.
      bool failed(String k)=>!owner.selectedMedia.containsKey(k) && !owner.savedCopySlots.contains(k) &&
        SmartPreparationService.varietyRecoverableStates.contains(owner.plan?.tasks[k]) &&
        // A network failure is retried on Quark, not treated as a dead copy.
        !SmartPreparationService.varietyNetworkStates.contains(owner.plan?.tasks[k]);
      return members.where(owner.selectedMedia.containsKey).firstOrNull ??
        members.where((k)=>owner.choices.containsKey(k) && !failed(k)).firstOrNull ??
        members.where(preferred.containsKey).firstOrNull ?? members.first;
    }
    _representative=representative;
    VarietyEpisode groupEpisode(String group)=>episode(groups[group]!.where((k)=>episode(k).key==group).firstOrNull??representative(group));
    final failedWhole={for(final k in groups.keys)
      if(owner.plan?.tasks[k]!=null && !owner.selectedMedia.containsKey(k) &&
          SmartPreparationService.varietyRecoverableStates.contains(owner.plan!.tasks[k]) && groupEpisode(k).whole)
        groupEpisode(k).base};
    if(changed||_projectionMore!=_more||!setEquals(_projectionFailed,failedWhole))_visibleCache=VarietyEpisode.visible(groups.keys,groupEpisode,more:_more,failedWhole:failedWhole);
    _projectionFailed=failedWhole;
    final visibleKeys=_visibleCache;
    // Once the page has opened on it, the entry stays put.
    if(!_entryFocused)_entrySlot=owner.varietyCurrentSlot;
    final last=_entrySlot;
    final entryKey=visibleKeys.isEmpty?null:
        (visibleKeys.where((k)=>last!=null&&groups[k]!.contains(last)).firstOrNull??visibleKeys.first);
    _hasEntry=entryKey!=null;
    if(!_entryFocused&&_hasEntry)WidgetsBinding.instance.addPostFrameCallback((_)=>_toEntry());
    _projectionOwner=owner;_projectionRevision=owner.catalogueRevision;
    _projectionYoutube=_youtube;_projectionMore=_more;_projectionAir=_airLabels;
    final result=Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Row(children: [
        Expanded(
            child: TvTile(
                focusNode: widget.primary,
                onPressed: () {
                  if (!_busy) {
                    _discover(force:true);
                    _discoverYoutube(force: true);
                  }
                },
                child: const Padding(
                    padding: EdgeInsets.all(7), child: Text('刷新节目目录')))),
        const SizedBox(width: 10),
        Expanded(
            child: TvTile(
                focusNode: widget.moreFocus,
                onPressed: widget.moreResources,
                child: const Padding(
                    padding: EdgeInsets.all(7), child: Text('更多资源')))),
        const SizedBox(width: 10),
        if (widget.library != null) ...[
          Expanded(
              child: TvTile(
                  focusNode: widget.libraryFocus,
                  onPressed: widget.library!,
                  child: const Padding(
                      padding: EdgeInsets.all(7), child: Text('片库查找')))),
          const SizedBox(width: 10),
        ],
        // In the button row, so DOWN from any button lands on the first programmes.
        SizedBox(width: 130, child: TvTile(
            onPressed: () async {
              final value = !_more;
              if (await owner.service.preferences.setBool(_key, value) && mounted)
                setState(() => _more = value);
            },
            child: Padding(
                padding: const EdgeInsets.all(7),
                child: Text('${_more ? '✓ ' : ''}花絮等'))))
      ]),
      const SizedBox(height: 4),
      // The full progress view only while nothing is listed yet; afterwards
      // every status shares one line so the programme grid keeps its room.
      if (_visible && !directoryAvailable && (owner.discovering || _youtubeWork != null))
        PreparationProgressView(owner, key: ObjectKey(owner), discovery: true,
            discoveryElapsed: () {
              final youtube = _youtubeClock?.elapsed ?? Duration.zero;
              final quark = owner.pageDiscovery.elapsed;
              return youtube > quark ? youtube : quark;
            },
            available: directoryAvailable),
      WaitedText(_statusLine(owner, directoryAvailable, visibleKeys.isEmpty),
          since: _busy && _error.isEmpty ? _busySince : null,
          style: TextStyle(fontSize: 12,
              color: _error.isNotEmpty || _busy || _waitingFor != null ? Colors.amber : Colors.white70)),
      const SizedBox(height: 4),
      Expanded(
          child: visibleKeys.isEmpty
              ? Center(child: Text(owner.discovering || _youtubeWork != null
                  ? '正在查找节目，找到后会列在这里'
                  : groups.isEmpty
                  ? '暂未找到节目资源，可点“刷新节目目录”或“更多资源”'
                  : '找到 ${groups.length} 个条目，但未能识别期数，点“花絮等”可查看'))
              : GridView.count(
                  crossAxisCount: 4,
                  childAspectRatio: 4.2,
                  mainAxisSpacing: 6,
                  crossAxisSpacing: 6,
                  children: [
                      for (final key in visibleKeys)
                        TvTile(
                            focusNode: key==entryKey?_entryFocus:null,
                            onPressed: () => _press(key),
                            onLongPress: () => _sourceDetails(key),
                            child: Padding(
                                padding: const EdgeInsets.symmetric(horizontal: 8),
                                child: Center(
                                    child: Text(groupEpisode(key).label,
                                        maxLines: 2,
                                        textAlign: TextAlign.center,
                                        overflow: TextOverflow.ellipsis,
                                        style: const TextStyle(fontSize: 12, height: 1.25)))))
                    ])),
    ]);
    buildClock.stop();
    _labels = {for (final key in visibleKeys) key: groupEpisode(key).label};
    final now=DateTime.now();
    if (_lastMeasure==null || (_measuredCount!=allKeys.length || buildClock.elapsedMilliseconds>=32) && now.difference(_lastMeasure!)>=const Duration(seconds:30)) {
      _lastMeasure=now;_measuredCount=allKeys.length;
      searchTrace('catalogueBuild',{'work':searchShareKey(owner.target.key),'raw':allKeys.length,'groups':groups.length,'visible':visibleKeys.length,'buildUs':buildClock.elapsedMicroseconds});
    }
    return result;
  }
}
