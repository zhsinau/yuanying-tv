import '../playback/preparation_progress.dart';
import 'dart:async';
import 'package:flutter/material.dart';
import '../playback/smart_preparation_service.dart';

/// Repaints this small estimate only; does not notify or re-run discovery/progress reconciliation.
class PreparationProgressView extends StatefulWidget {
  final SmartPreparationService owner;
  final bool discovery;
  final bool available;
  final Duration Function()? discoveryElapsed;
  const PreparationProgressView(this.owner,{super.key,this.discovery=false,this.available=false,this.discoveryElapsed});
  @override State<PreparationProgressView> createState()=>_ProgressState();
}
class _ProgressState extends State<PreparationProgressView> {
  Timer? timer;
  int _discoveryPercent = 0;
  @override void initState(){super.initState();timer=Timer.periodic(const Duration(seconds:1),(_){if(mounted&&(widget.discovery || widget.owner.estimating))setState((){});});}
  @override void dispose(){timer?.cancel();super.dispose();}
  @override Widget build(BuildContext context){final o=widget.owner;
    if (widget.discovery) {
      if (widget.available) return const Text('节目目录可用 · 100%（其余来源仍在探查）');
      final estimate = PreparationProgress.discoveryEstimate(
          widget.discoveryElapsed?.call() ?? o.pageDiscovery.elapsed);
      if (estimate > _discoveryPercent) _discoveryPercent = estimate;
      final progress = _discoveryPercent;
      return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text(progress == 95 ? '探查仍在继续，请稍候 · 95%' : '探查节目目录中 · 估算 $progress%'),
        LinearProgressIndicator(value: progress / 100),
      ]);
    }
    if(o.sampleReady&&o.preparationStarted!=null)return const Text('下一待看资源已准备 · 100%',style:TextStyle(color:Colors.white70,fontSize:12));
    if(!o.estimating)return const SizedBox.shrink();
    return Column(crossAxisAlignment:CrossAxisAlignment.start,children:[
      Text('${o.phase} · 估算 ${o.progress}%（完成以实际验证为准）',style:const TextStyle(color:Colors.white70,fontSize:12)),
      LinearProgressIndicator(value:o.progress/100),
    ]);
  }
}

/// A status line that counts the seconds while something is being waited for,
/// so a step that takes a minute does not look stuck.
class WaitedText extends StatefulWidget {
  final String text;
  final DateTime? since;
  final TextStyle style;
  const WaitedText(this.text, {super.key, this.since, required this.style});
  @override State<WaitedText> createState() => _WaitedTextState();
}
class _WaitedTextState extends State<WaitedText> {
  Timer? _timer;
  void _sync() {
    if (widget.since == null) { _timer?.cancel(); _timer = null; }
    else _timer ??= Timer.periodic(const Duration(seconds: 1), (_) { if (mounted) setState(() {}); });
  }
  @override void initState() { super.initState(); _sync(); }
  @override void didUpdateWidget(WaitedText old) { super.didUpdateWidget(old); _sync(); }
  @override void dispose() { _timer?.cancel(); super.dispose(); }
  @override Widget build(BuildContext context) {
    final since = widget.since;
    final waited = since == null ? 0 : DateTime.now().difference(since).inSeconds;
    return Text(waited < 3 ? widget.text : '${widget.text} · 已等 $waited 秒',
        maxLines: 1, overflow: TextOverflow.ellipsis, style: widget.style);
  }
}
