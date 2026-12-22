import 'ui_style.dart';
import 'package:flutter/material.dart';
import '../models/provider_catalog.dart';
import '../providers/discovery_hub.dart';
import 'tv_tile.dart';

class ProviderMenuEditor extends StatefulWidget {
  final DiscoveryHub hub;
  final String provider;
  const ProviderMenuEditor(
      {super.key, required this.hub, required this.provider});
  @override
  State<ProviderMenuEditor> createState() => _ProviderMenuEditorState();
}

class _ProviderMenuEditorState extends State<ProviderMenuEditor> {
  late final List<String> _selected =
      widget.hub.columns(widget.provider).map((column) => column.id).toList();
  String? _error;
  late bool _enabled = widget.hub.feed(widget.provider).enabled;
  @override
  Widget build(BuildContext context) => Dialog(
      child: SizedBox(
          width: 680,
          height: MediaQuery.sizeOf(context).height * .8,
          child: Padding(
              padding: const EdgeInsets.all(22),
              child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text('栏目管理', style: TextStyle(fontSize: UiStyle.settingsTitleSize)),
                    const SizedBox(height: 8),
                    const Text('选择显示的栏目；使用箭头调整顺序',
                        style: TextStyle(color: Colors.white60)),
                    SizedBox(
                        height: 40,
                        child: TvTile(
                            onPressed: () =>
                                setState(() => _enabled = !_enabled),
                            child: Center(
                                child: Text(
                                    '公开发现数据源：${_enabled ? '已启用' : '已关闭'}')))),
                    Expanded(
                        child: ListView(children: [
                      for (final id in _selected)
                        _row(
                            widget.hub
                                .menu(widget.provider)
                                .supported
                                .firstWhere((column) => column.id == id),
                            true),
                      for (final column
                          in widget.hub.menu(widget.provider).supported)
                        if (!_selected.contains(column.id)) _row(column, false),
                    ])),
                    if (_error != null)
                      Text(_error!,
                          style: const TextStyle(color: Colors.orangeAccent)),
                    Row(children: [
                      Expanded(
                          child: TvTile(
                              onPressed: () async {
                                try {
                                  await widget.hub
                                      .saveColumns(widget.provider, _selected);
                                  await widget.hub
                                      .enable(widget.provider, _enabled);
                                  if (context.mounted)
                                    Navigator.pop(context, true);
                                } catch (_) {
                                  if (mounted)
                                    setState(() => _error = '保存失败，请重试');
                                }
                              },
                              child: const Padding(
                                  padding: EdgeInsets.all(12),
                                  child: Center(child: Text('保存'))))),
                      const SizedBox(width: 12),
                      Expanded(
                          child: TvTile(
                              onPressed: () => Navigator.pop(context),
                              child: const Padding(
                                  padding: EdgeInsets.all(12),
                                  child: Center(child: Text('取消'))))),
                    ]),
                  ]))));
  Widget _row(ProviderColumn column, bool selected) => Padding(
      padding: const EdgeInsets.symmetric(vertical: 5),
      child: Row(children: [
        Expanded(
            child: TvTile(
                onPressed: () => setState(() {
                      if (selected) {
                        if (_selected.length > 1)
                          _selected.remove(column.id);
                        else
                          _error = '请至少保留一个栏目';
                      } else {
                        _selected.add(column.id);
                        _error = null;
                      }
                    }),
                child: Padding(
                    padding: const EdgeInsets.all(10),
                    child: Text('${selected ? '✓' : '＋'}  ${column.title}')))),
        if (selected) ...[
          const SizedBox(width: 8),
          _move(column.id, -1, Icons.arrow_upward),
          const SizedBox(width: 8),
          _move(column.id, 1, Icons.arrow_downward),
        ],
      ]));
  Widget _move(String id, int delta, IconData icon) => SizedBox(
      width: 44,
      height: 38,
      child: TvTile(
          onPressed: () => setState(() {
                final from = _selected.indexOf(id), to = from + delta;
                if (to >= 0 && to < _selected.length) {
                  _selected.removeAt(from);
                  _selected.insert(to, id);
                }
              }),
          child: Icon(icon, size: 20)));
}
