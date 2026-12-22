import 'dart:async';
import 'package:flutter/material.dart';
import '../playback/pansou.dart';
import '../playback/resource.dart';
import '../playback/serial_content_controller.dart';
import 'tv_tile.dart';

/// Only the original share reader is accepted: no mutation/playback callbacks.
class ReadonlyResourceDirectory extends StatefulWidget {
  final ShareFile selected;
  final SerialDirectoryReader read;
  const ReadonlyResourceDirectory(
      {super.key, required this.selected, required this.read});
  @override
  State<ReadonlyResourceDirectory> createState() => _DirectoryState();
}

class _DirectoryState extends State<ReadonlyResourceDirectory> {
  final _parents = <(String, String)>[];
  Cancellation? _token;
  List<ShareFile> _files = [];
  String _error = '', _path = '';
  String _fid = '';
  bool _loading = true, _complete = true;
  @override
  void initState() {
    super.initState();
    final f = widget.selected;
    _fid = f.parentId;
    _path = f.path.contains('/')
        ? f.path.substring(0, f.path.lastIndexOf('/'))
        : f.share.name;
    _load();
  }

  Future<void> _load() async {
    _token?.cancel();
    final t = Cancellation();
    _token = t;
    setState(() {
      _loading = true;
      _error = '';
      _files = [];
    });
    try {
      if (widget.selected.accountOwned)
        throw const PlaybackFailure('ORIGINAL_SHARE_UNAVAILABLE');
      final r = await widget
          .read(widget.selected.share, _fid, _path, t)
          .timeout(const Duration(seconds: 15));
      if (!mounted || !identical(t, _token)) return;
      setState(() {
        _files = r.files;
        _complete = r.complete;
      });
    } catch (e) {
      if (mounted && identical(t, _token))
        setState(() =>
            _error = e is PlaybackFailure ? e.message : '原始分享目录暂时无法访问，请稍后重试');
    } finally {
      if (mounted && identical(t, _token)) setState(() => _loading = false);
    }
  }

  bool _back() {
    if (_parents.isEmpty) return true;
    final p = _parents.removeLast();
    _fid = p.$1;
    _path = p.$2;
    _load();
    return false;
  }

  @override
  void dispose() {
    _token?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => WillPopScope(
      onWillPop: () async => _back(),
      child: Dialog(
          child: SizedBox(
              width: 760,
              height: 480,
              child: Padding(
                  padding: const EdgeInsets.all(18),
                  child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text('原始分享目录（只读）',
                            style: Theme.of(context).textTheme.titleLarge),
                        Text(_path, maxLines: 2),
                        if (_loading) const LinearProgressIndicator(),
                        if (_error.isNotEmpty)
                          Text(_error,
                              style: const TextStyle(color: Colors.amber)),
                        if (!_complete) const Text('目录未读取完整，不能据此判断缺失文件'),
                        Expanded(
                            child: ListView(children: [
                          for (final f in _files)
                            Padding(
                                padding:
                                    const EdgeInsets.symmetric(vertical: 3),
                                child: TvTile(
                                    autofocus: f.id == widget.selected.id,
                                    onPressed: () {
                                      if (f.directory) {
                                        _parents.add((_fid, _path));
                                        _fid = f.id;
                                        _path = '$_path/${f.name}';
                                        _load();
                                      }
                                    },
                                    child: Padding(
                                        padding: const EdgeInsets.all(10),
                                        child: Text(
                                            '${f.id == widget.selected.id ? '▶ ' : ''}${f.directory ? '📁 ' : ''}${f.name}${f.directory ? '' : ' · ${(f.size / 1073741824).toStringAsFixed(2)} GiB'}'))))
                        ])),
                        Row(children: [
                          TextButton(
                              onPressed: () {
                                if (_back()) Navigator.pop(context);
                              },
                              child: const Text('返回')),
                          if (!_loading)
                            TextButton(
                                onPressed: _load, child: const Text('重试读取'))
                        ])
                      ])))));
}
