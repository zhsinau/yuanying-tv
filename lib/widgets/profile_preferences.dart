import 'package:flutter/material.dart';
import '../providers/personalization.dart';
import 'tv_tile.dart';

const profileContentTypes = {
  'movie': '电影',
  'tv': '电视剧',
  'variety': '综艺',
  'animation': '动画',
  'documentary': '纪录片',
};
const profileGenreTags = [
  '悬疑',
  '犯罪',
  '喜剧',
  '爱情',
  '剧情',
  '动作',
  '科幻',
  '历史',
  '家庭',
  '冒险',
  '动画',
  '纪录片',
  '真人秀',
  '恋爱综艺',
  '美食纪录片',
];

class ProfilePreferences extends StatefulWidget {
  final Personalization people;
  final ViewerProfile profile;
  const ProfilePreferences(
      {super.key, required this.people, required this.profile});
  @override
  State<ProfilePreferences> createState() => _ProfilePreferencesState();
}

class _ProfilePreferencesState extends State<ProfilePreferences> {
  late final _genres = {
    ...widget.profile.movieSeeds,
    ...widget.profile.tvSeeds
  };
  late final _types = widget.profile.contentTypes.toSet();
  bool _saving = false;
  Widget _tag(String id, String label, Set<String> values) => SizedBox(
        width: label.length > 3 ? 140 : 112,
        height: 44,
        child: TvTile(
            key: ValueKey(id),
            selected: values.contains(id),
            onPressed: () => setState(
                () => values.contains(id) ? values.remove(id) : values.add(id)),
            child: Row(mainAxisAlignment: MainAxisAlignment.center, children: [
              Icon(
                  values.contains(id)
                      ? Icons.check_box
                      : Icons.check_box_outline_blank,
                  size: 18),
              const SizedBox(width: 6),
              Text(label),
            ])),
      );
  @override
  Widget build(BuildContext context) => Dialog(
          child: SizedBox(
        width: 740,
        height: MediaQuery.sizeOf(context).height * .82,
        child: Padding(
            padding: const EdgeInsets.all(20),
            child:
                Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text('兴趣偏好 · ${widget.profile.name}',
                  style: const TextStyle(fontSize: 22)),
              const SizedBox(height: 8),
              const Text('选几个喜欢的方向即可；以后随时修改，实际观看会逐渐调整推荐。',
                  style: TextStyle(color: Colors.white60, fontSize: 14)),
              const SizedBox(height: 12),
              Expanded(
                  child: SingleChildScrollView(
                      child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                    const Text('内容类型'),
                    const SizedBox(height: 8),
                    Wrap(spacing: 8, runSpacing: 8, children: [
                      for (final e in profileContentTypes.entries)
                        _tag(e.key, e.value, _types)
                    ]),
                    const SizedBox(height: 16),
                    const Text('题材与方向'),
                    const SizedBox(height: 8),
                    Wrap(spacing: 8, runSpacing: 8, children: [
                      for (final tag in profileGenreTags)
                        _tag(tag, tag, _genres)
                    ]),
                  ]))),
              const SizedBox(height: 12),
              Row(children: [
                Expanded(
                    child: TvTile(
                        autofocus: true,
                        onPressed: () async {
                          if (_saving) return;
                          setState(() => _saving = true);
                          try {
                            await widget.people.saveInitialPreferences(
                                widget.profile.id,
                                genres: _genres.toList(),
                                types: _types.toList());
                            if (mounted) Navigator.pop(context);
                          } catch (_) {
                            if (mounted) {
                              setState(() => _saving = false);
                              ScaffoldMessenger.of(context).showSnackBar(
                                  const SnackBar(content: Text('保存未成功，请重试')));
                            }
                          }
                        },
                        child: Padding(
                            padding: const EdgeInsets.all(12),
                            child: Center(
                                child: Text(_saving ? '正在保存…' : '保存'))))),
                const SizedBox(width: 12),
                SizedBox(
                    width: 110,
                    child: TvTile(
                        onPressed: () => Navigator.pop(context),
                        child: const Padding(
                            padding: EdgeInsets.all(12),
                            child: Center(child: Text('取消'))))),
              ]),
            ])),
      ));
}
