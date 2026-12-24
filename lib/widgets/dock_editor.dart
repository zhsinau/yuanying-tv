import 'ui_style.dart';
import 'package:flutter/material.dart';
import 'app_presentation.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';
import '../models/app.dart';
import '../providers/apps_service.dart';
import '../providers/dock_service.dart';
import 'discovery_widgets.dart';
import 'apps_browser.dart';
import 'tv_tile.dart';

class DockEditor extends StatefulWidget {
  const DockEditor({super.key});
  @override
  State<DockEditor> createState() => _DockEditorState();
}

class _DockEditorState extends State<DockEditor> {
  late final List<String> _selected;
  bool _sorting = false;
  String? _moving;
  final _orderNodes = <String, FocusNode>{};
  bool _saving = false;
  String? _error;
  @override
  void initState() {
    super.initState();
    _selected = context
        .read<DockService>()
        .apps(context.read<AppsService>().applications)
        .map((app) => app.packageName)
        .toList();
  }

  void _toggle(App app) => setState(() {
        if (_selected.contains(app.packageName)) {
          _selected.remove(app.packageName);
        } else {
          _selected.add(app.packageName);
        }
      });
  void _move(String package, int direction) => setState(() {
        final old = _selected.indexOf(package);
        final target = old + direction;
        if (old < 0 || target < 0 || target >= _selected.length) return;
        _selected.removeAt(old);
        _selected.insert(target, package);
        WidgetsBinding.instance.addPostFrameCallback((_) {
          final node = _orderNodes[package];
          if (!mounted || node == null) return;
          node.requestFocus();
          // The row keeps its focus while it moves, so the list has to follow it here.
          final row = node.context;
          if (row != null) Scrollable.ensureVisible(row, alignment: .5);
        });
      });
  Future<void> _save() async {
    if (_saving) return;
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      await context.read<DockService>().save(_selected);
      if (mounted) Navigator.pop(context);
    } catch (_) {
      if (mounted)
        setState(() => _error =
            homeText(context, '保存失败，请重试', 'Could not save. Please retry.'));
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final apps = context
        .read<AppsService>()
        .applications
        .where((app) => !app.hidden)
        .toList();
    final byPackage = {for (final app in apps) app.packageName: app};
    final ordered = _selected
        .where(byPackage.containsKey)
        .map((name) => byPackage[name]!)
        .toList();
    return Dialog(
      insetPadding: const EdgeInsets.all(24),
      child: SizedBox(
          width: 840,
          height: MediaQuery.sizeOf(context).height * 0.86,
          child: Padding(
              padding: const EdgeInsets.all(24),
              child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(homeText(context, '编辑常用应用', 'Edit favorite apps'),
                        style: const TextStyle(
                            fontSize: UiStyle.settingsTitleSize, fontWeight: FontWeight.w600)),
                    const SizedBox(height: 12),
                    Row(children: [
                      Expanded(
                          child: TvTile(
                              selected: !_sorting,
                              onPressed: () => setState(() => _sorting = false),
                              child: Padding(
                                  padding: const EdgeInsets.all(12),
                                  child: Center(
                                      child: Text(homeText(
                                          context, '选择应用', 'Select apps')))))),
                      const SizedBox(width: 12),
                      Expanded(
                          child: TvTile(
                              selected: _sorting,
                              onPressed: () => setState(() => _sorting = true),
                              child: Padding(
                                  padding: const EdgeInsets.all(12),
                                  child: Center(
                                      child: Text(homeText(
                                          context, '调整顺序', 'Reorder')))))),
                    ]),
                    const SizedBox(height: 14),
                    Expanded(
                        child: _sorting
                            ? ordered.isEmpty
                                ? Center(
                                    child: Text(homeText(
                                        context,
                                        '请先选择常用应用',
                                        'Select apps first')))
                                : Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                        Text(
                                            homeText(
                                                context,
                                                '上下选择 · OK 开始/结束排序 · 排序时上下移动（最上面的排在最前）',
                                                'Up/down selects · OK toggles reordering · Up/down moves (top = first)'),
                                            style: const TextStyle(
                                                color: Colors.white54)),
                                        const SizedBox(height: 10),
                                        Expanded(
                                            child: ListView.separated(
                                                itemCount: ordered.length,
                                                // A moved row stays the same widget, so it keeps its focus outline.
                                                // Every second child is a separator.
                                                findChildIndexCallback: (key) {
                                                  final i = ordered.indexWhere((app) => key == ValueKey('order-${app.packageName}'));
                                                  return i < 0 ? null : i * 2;
                                                },
                                                separatorBuilder: (_, __) =>
                                                    const SizedBox(height: 8),
                                                itemBuilder: (context, index) {
                                                  final app = ordered[index];
                                                  return TvTile(
                                                      key: ValueKey(
                                                          'order-${app.packageName}'),
                                                      autofocus: index == 0,
                                                      focusNode: _orderNodes
                                                          .putIfAbsent(
                                                              app.packageName,
                                                              () =>
                                                                  FocusNode()),
                                                      selected: _moving ==
                                                          app.packageName,
                                                      onPressed: () => setState(
                                                          () => _moving = _moving ==
                                                                  app
                                                                      .packageName
                                                              ? null
                                                              : app
                                                                  .packageName),
                                                      onDirection: (key) {
                                                        if (_moving ==
                                                                app
                                                                    .packageName &&
                                                            (key ==
                                                                    LogicalKeyboardKey
                                                                        .arrowUp ||
                                                                key ==
                                                                    LogicalKeyboardKey
                                                                        .arrowDown)) {
                                                          _move(
                                                              app.packageName,
                                                              key ==
                                                                      LogicalKeyboardKey
                                                                          .arrowUp
                                                                  ? -1
                                                                  : 1);
                                                          return KeyEventResult
                                                              .handled;
                                                        }
                                                        return KeyEventResult
                                                            .ignored;
                                                      },
                                                      child: Padding(
                                                          padding:
                                                              const EdgeInsets
                                                                  .all(12),
                                                          child: Row(children: [
                                                            Text('${index + 1}',
                                                                style: const TextStyle(
                                                                    color: Colors
                                                                        .white54)),
                                                            const SizedBox(
                                                                width: 16),
                                                            AppIcon(
                                                                app: app,
                                                                size: 32),
                                                            const SizedBox(
                                                                width: 16),
                                                            Expanded(
                                                                child: Text(
                                                                    displayAppName(
                                                                        app),
                                                                    maxLines: 1,
                                                                    overflow:
                                                                        TextOverflow
                                                                            .ellipsis)),
                                                            TextButton.icon(
                                                                onPressed: () =>
                                                                    _move(
                                                                        app
                                                                            .packageName,
                                                                        -1),
                                                                icon: const Icon(
                                                                    Icons
                                                                        .arrow_upward,
                                                                    size: 18),
                                                                label:
                                                                    const Text(
                                                                        '上移')),
                                                            TextButton.icon(
                                                                onPressed: () =>
                                                                    _move(
                                                                        app
                                                                            .packageName,
                                                                        1),
                                                                icon: const Icon(
                                                                    Icons
                                                                        .arrow_downward,
                                                                    size: 18),
                                                                label:
                                                                    const Text(
                                                                        '下移')),
                                                          ])));
                                                })),
                                      ])
                            : GridView.builder(
                                key: const ValueKey('dock-selection'),
                                gridDelegate:
                                    const SliverGridDelegateWithMaxCrossAxisExtent(
                                        maxCrossAxisExtent: 180,
                                        mainAxisExtent: 110,
                                        crossAxisSpacing: 12,
                                        mainAxisSpacing: 12),
                                itemCount: apps.length,
                                itemBuilder: (context, index) {
                                  final app = apps[index];
                                  final selected =
                                      _selected.contains(app.packageName);
                                  return TvTile(
                                      key:
                                          ValueKey('select-${app.packageName}'),
                                      selected: selected,
                                      autofocus: index == 0,
                                      onPressed: () => _toggle(app),
                                      child: Padding(
                                          padding: const EdgeInsets.all(10),
                                          child: Column(
                                              mainAxisAlignment:
                                                  MainAxisAlignment.center,
                                              children: [
                                                Row(
                                                    mainAxisAlignment:
                                                        MainAxisAlignment
                                                            .center,
                                                    children: [
                                                      AppIcon(
                                                          app: app, size: 36),
                                                      if (selected) ...[
                                                        const SizedBox(
                                                            width: 8),
                                                        const Icon(
                                                            Icons.check_circle,
                                                            size: 20)
                                                      ]
                                                    ]),
                                                const SizedBox(height: 10),
                                                Text(displayAppName(app),
                                                    maxLines: 1,
                                                    overflow:
                                                        TextOverflow.ellipsis),
                                              ])));
                                })),
                    Text('已选 ${_selected.length} 个 · 其他应用可从“全部应用”打开',
                        style: const TextStyle(color: Colors.white70)),
                    if (_error != null)
                      Text(_error!,
                          style: const TextStyle(color: Colors.amber)),
                    const SizedBox(height: 14),
                    Row(children: [
                      Expanded(
                          child: TvTile(
                              onPressed: _save,
                              child: Padding(
                                  padding: const EdgeInsets.all(12),
                                  child: Center(
                                      child: Text(
                                          homeText(context, '保存', 'Save')))))),
                      const SizedBox(width: 12),
                      Expanded(
                          child: TvTile(
                              onPressed: () => Navigator.pop(context),
                              child: Padding(
                                  padding: const EdgeInsets.all(12),
                                  child: Center(
                                      child: Text(homeText(
                                          context, '取消', 'Cancel')))))),
                    ]),
                  ]))),
    );
  }

  @override
  void dispose() {
    for (final node in _orderNodes.values) {
      node.dispose();
    }
    super.dispose();
  }
}
