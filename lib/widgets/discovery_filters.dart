import 'package:flutter/material.dart';
import 'tv_tile.dart';

class DiscoveryFilters extends StatefulWidget {
  final String provider;
  final Map<String, String> initial;
  final String column;
  final Set<String>? allowedFields;
  final String? title;
  const DiscoveryFilters(
      {super.key,
      required this.provider,
      required this.initial,
      required this.column, this.allowedFields, this.title});
  @override
  State<DiscoveryFilters> createState() => _DiscoveryFiltersState();
}

class _DiscoveryFiltersState extends State<DiscoveryFilters> {
  late final values = Map<String, String>.from(widget.initial);
  @override
  Widget build(BuildContext context) {
    final douban = widget.provider == 'douban';
    final rows = douban
        ? <String, Map<String, String>>{
            'era': {
              '': '全部',
              '2020年代': '2020s',
              '2010年代': '2010s',
              '2000年代': '2000s',
              '1990年代': '1990s',
              '1980年代': '1980s'
            },
            'genre': widget.column == 'variety' ? {
              '': '全部', '真人秀': '真人秀', '脱口秀': '脱口秀',
              '音乐': '音乐', '歌舞': '歌舞', '喜剧': '喜剧', '运动': '运动',
            } : {
              '': '全部',
              '剧情': '剧情',
              '喜剧': '喜剧',
              '悬疑': '悬疑',
              '科幻': '科幻',
              '动画': '动画',
              '纪录片': '纪录片'
            },
            'region': {
              '': '全部',
              '中国大陆': '大陆',
              '中国香港': '香港',
              '中国台湾': '台湾',
              '美国': '美国',
              '英国': '英国',
              '日本': '日本',
              '韩国': '韩国'
            },
            'score': {'0': '全部', '6': '6+', '7': '7+', '8': '8+', '9': '9+'},
            'sort': {'U': '热门', 'S': '高分', 'R': '最新'},
          }
        : <String, Map<String, String>>{
            'sort': {'2': '热门', '4': '高分', '0': '最近更新'},
          };
    if (widget.allowedFields != null) rows.removeWhere((key, _) => !widget.allowedFields!.contains(key));
    const labels = {
      'type': '内容',
      'era': '年代',
      'genre': '类型',
      'region': '地区',
      'score': '评分',
      'sort': '排序'
    };
    return Dialog(
        child: SizedBox(
            width: 820,
            height: MediaQuery.sizeOf(context).height * .8,
            child: Padding(
                padding: const EdgeInsets.all(22),
                child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(widget.title ?? (douban ? '豆瓣内容筛选' : '内容排序'),
                          style: const TextStyle(fontSize: 25)),
                      const SizedBox(height: 10),
                      if (douban)
                        const Text('年代按豆瓣分类，可能包含重映作品',
                            style:
                                TextStyle(fontSize: 13, color: Colors.white54)),
                      Expanded(
                          child: ListView(children: [
                        for (final row in rows.entries)
                          Padding(
                              padding: const EdgeInsets.symmetric(vertical: 9),
                              child: Row(children: [
                                SizedBox(
                                    width: 104, child: Text(labels[row.key]!)),
                                Expanded(
                                    child: SizedBox(
                                        height: 40,
                                        child: ListView(
                                            scrollDirection: Axis.horizontal,
                                            children: [
                                              for (final option
                                                  in row.value.entries)
                                                Padding(
                                                    padding:
                                                        const EdgeInsets.only(
                                                            right: 8),
                                                    child: SizedBox(
                                                        width: 88,
                                                        child: TvTile(
                                                            selected: (values[row.key] ??
                                                                    row
                                                                        .value
                                                                        .keys
                                                                        .first) ==
                                                                option.key,
                                                            onPressed: () => setState(
                                                                () => values[row.key] =
                                                                    option.key),
                                                            child: Center(
                                                                child: Text(option.value))))),
                                            ]))),
                              ])),
                      ])),
                      Row(children: [
                        Expanded(
                            child: TvTile(
                                onPressed: () {
                                  for (final row in rows.entries)
                                    values.putIfAbsent(
                                        row.key, () => row.value.keys.first);
                                  Navigator.pop(context, values);
                                },
                                child: const Padding(
                                    padding: EdgeInsets.all(12),
                                    child: Center(child: Text('应用'))))),
                        const SizedBox(width: 12),
                        Expanded(
                            child: TvTile(
                                onPressed: () => Navigator.pop(context),
                                child: const Padding(
                                    padding: EdgeInsets.all(12),
                                    child: Center(child: Text('取消'))))),
                      ]),
                    ]))));
  }
}
