import 'dart:convert';
import 'package:flutter/services.dart';
import 'package:flutter/material.dart';
import '../playback/smart_preparation.dart';

/// Uses the parser's stable keys; remote focus and back use Flutter's dialog route.
/// Returns a slot, 'discover', or 'season:N' (search that season only).
/// A whole-series entry can hold several seasons: they are shown one at a
/// time, newest found first, with a row to switch; [totalSeasons] (TMDB) adds
/// seasons not found yet.
Future<String?> showSmartStartDialog(
    BuildContext context, Iterable<String> slots,
    {String? initial, required bool variety, int totalSeasons = 0}) {
  final keys = SmartSlots.ordered(slots);
  int? seasonOf(String k) {
    final m = RegExp(r'^(\d+):\d+$').firstMatch(k);
    return m == null ? null : int.parse(m[1]!);
  }
  final found = {for (final k in keys) if (seasonOf(k) != null) seasonOf(k)!};
  final seasons = variety
      ? <int>[]
      : ({...found, for (var i = 1; i <= totalSeasons && i <= 60; i++) i}.toList()..sort());
  var season = (initial != null ? seasonOf(initial) : null) ??
      (found.isEmpty ? null : found.reduce((a, b) => a > b ? a : b));
  return showDialog<String>(
      context: context,
      builder: (ctx) => StatefulBuilder(builder: (ctx, setState) {
            final shown = seasons.length > 1 && season != null
                ? keys.where((k) => seasonOf(k) == null || seasonOf(k) == season).toList()
                : keys;
            return SimpleDialog(
                title: Text(variety ? '选择开始观看的期数 / 日期' : '选择开始观看的集数'),
                children: [
                  if (seasons.length > 1)
                    Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
                        child: Wrap(spacing: 6, runSpacing: 4, children: [
                          for (final s in seasons)
                            TextButton(
                                onPressed: () {
                                  if (found.contains(s)) {
                                    setState(() => season = s);
                                  } else {
                                    Navigator.pop(ctx, 'season:$s');
                                  }
                                },
                                child: Text(
                                    found.contains(s) ? '第$s季${s == season ? ' ✓' : ''}' : '第$s季（查找）'))
                        ])),
                  if (keys.isEmpty)
                    const Padding(
                        padding: EdgeInsets.all(16),
                        child: Text('暂未找到可用资源，可继续探查或稍后再试')),
                  if (initial != null && !keys.contains(initial))
                    Padding(
                        padding: const EdgeInsets.all(16),
                        child: Text(
                            '${SmartSlots.label(initial)} 暂未找到可靠资源，请继续探查或主动选择其他内容')),
                  for (final key in shown)
                    Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 16),
                        child: TextButton(
                            autofocus: key == initial ||
                                (!shown.contains(initial) && key == shown.first),
                            onPressed: () => Navigator.pop(ctx, key),
                            child: Text(
                                '${SmartSlots.label(key)}${key == initial ? '（默认）' : ''}'))),
                  // Same widget shape as the episode rows, so D-pad focus
                  // moves through every row in order.
                  Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 16),
                      child: TextButton(
                          autofocus: keys.isEmpty,
                          onPressed: () => Navigator.pop(ctx, 'discover'),
                          child: const Text('继续探查资源'))),
                  Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 16),
                      child: TextButton(
                          onPressed: () => Navigator.pop(ctx),
                          child: const Text('取消'))),
                ]);
          }));
}

/// User intent only. Resolve to an existing parser-generated identity after discovery.
class SmartStartIntent {
  final int? number;
  final String? date, part;
  final bool variety, browse;
  const SmartStartIntent(
      {this.number,
      this.date,
      this.part,
      this.variety = false,
      this.browse = false});
  List<String> resolve(Iterable<String> keys) => keys.where((key) {
        if (!variety) {
          final m = RegExp(r'^(\d+):(\d+)$').firstMatch(key);
          return m != null && int.tryParse(m[2]!) == number;
        }
        try {
          final v = jsonDecode(key) as List;
          return v[0] == 'variety' &&
              (date != null
                  ? v[1] == date
                  : int.tryParse(v[2]?.toString() ?? '') == number) &&
              v[3] == part;
        } catch (_) {
          return false;
        }
      }).toList();
}

Future<SmartStartIntent?> showSmartStartIntentDialog(BuildContext context,
        {required bool variety, String? initial}) =>
    showDialog<SmartStartIntent>(
        context: context,
        builder: (_) => _StartIntentDialog(variety: variety, initial: initial));

class _StartIntentDialog extends StatefulWidget {
  final bool variety;
  final String? initial;
  const _StartIntentDialog({required this.variety, this.initial});
  @override
  State<_StartIntentDialog> createState() => _StartIntentDialogState();
}

class _StartIntentDialogState extends State<_StartIntentDialog> {
  final input = TextEditingController();
  bool dateMode = false;
  String? part, error;
  @override
  void initState() {
    super.initState();
    input.text = '1';
    if (widget.initial != null) {
      try {
        if (widget.variety) {
          final v = jsonDecode(widget.initial!) as List;
          dateMode = v[1] != null;
          input.text = (v[1] ?? v[2] ?? '1').toString();
          part = v[3];
        } else
          input.text = widget.initial!.split(':').last;
      } catch (_) {}
    }
  }

  @override
  void dispose() {
    input.dispose();
    super.dispose();
  }

  void confirm() {
    final number = int.tryParse(input.text),
        date = DateTime.tryParse(input.text);
    if (dateMode
        ? (date == null ||
            date.toIso8601String().substring(0, 10) != input.text)
        : (number == null || number < 1 || number > 999)) {
      setState(
          () => error = dateMode ? '请输入有效日期 YYYY-MM-DD' : '请输入1至999之间的集/期数');
      return;
    }
    Navigator.pop(
        context,
        SmartStartIntent(
            number: dateMode ? null : number,
            date: dateMode ? input.text : null,
            part: part,
            variety: widget.variety));
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
          title: Text(widget.variety ? '先选起始期数 / 日期' : '先选起始集数'),
          content: SizedBox(
              width: 440,
              child: Column(mainAxisSize: MainAxisSize.min, children: [
                const Text('这是起始意图，探查目录后才核对真实集/期身份；尚未开始转存。'),
                if (widget.variety)
                  Row(children: [
                    TextButton(
                        onPressed: () => setState(() {
                              dateMode = false;
                              input.text = '1';
                            }),
                        child: const Text('按期数')),
                    TextButton(
                        onPressed: () => setState(() {
                              dateMode = true;
                              input.text = DateTime.now()
                                  .toIso8601String()
                                  .substring(0, 10);
                            }),
                        child: const Text('按日期'))
                  ]),
                Row(children: [
                  if (!dateMode)
                    IconButton(
                        tooltip: '减一',
                        onPressed: () => setState(() => input.text =
                            ((int.tryParse(input.text) ?? 1) - 1)
                                .clamp(1, 999)
                                .toString()),
                        icon: const Icon(Icons.remove)),
                  Expanded(
                      child: TextField(
                          controller: input,
                          keyboardType: dateMode
                              ? TextInputType.datetime
                              : TextInputType.number,
                          inputFormatters: dateMode
                              ? []
                              : [FilteringTextInputFormatter.digitsOnly],
                          decoration: InputDecoration(
                              labelText: dateMode
                                  ? '日期 YYYY-MM-DD'
                                  : widget.variety
                                      ? '期数'
                                      : '集数'))),
                  if (!dateMode)
                    IconButton(
                        tooltip: '加一',
                        onPressed: () => setState(() => input.text =
                            ((int.tryParse(input.text) ?? 1) + 1)
                                .clamp(1, 999)
                                .toString()),
                        icon: const Icon(Icons.add))
                ]),
                if (widget.variety)
                  DropdownButton<String?>(
                      value: part,
                      items: [
                        for (final p in <String?>[null, '上', '中', '下'])
                          DropdownMenuItem(
                              value: p, child: Text(p ?? '完整 / 不分段'))
                      ],
                      onChanged: (v) => setState(() => part = v)),
                if (error != null)
                  Text(error!, style: const TextStyle(color: Colors.amber)),
              ])),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(context),
                child: const Text('取消')),
            TextButton(
                autofocus: true,
                onPressed: () => Navigator.pop(context,
                    SmartStartIntent(variety: widget.variety, browse: true)),
                child: Text(widget.variety ? '先查看可用期数' : '先查看可用集数')),
            TextButton(
                onPressed: confirm,
                child: const Text('按此起点开始探查')),
          ]);
}
