import 'ui_style.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import '../providers/personalization.dart';
import 'tv_tile.dart';
import 'profile_preferences.dart';

class RecommendationProfile extends StatelessWidget {
  const RecommendationProfile({super.key});
  @override
  Widget build(BuildContext context) {
    final people = context.watch<Personalization>();
    final learned = people.learned.entries.toList()
      ..sort((a, b) => b.value.compareTo(a.value));
    return Dialog(
        child: SizedBox(
            width: 650,
            height: MediaQuery.sizeOf(context).height * .8,
            child: Padding(
                padding: const EdgeInsets.all(24),
                child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text('推荐画像 · ${people.active.name}',
                          style: const TextStyle(fontSize: UiStyle.settingsTitleSize)),
                      const SizedBox(height: 16),
                      Wrap(spacing: 10, children: [
                        for (final profile in people.profiles)
                          SizedBox(
                              width: 100,
                              height: 40,
                              child: TvTile(
                                  selected: profile.id == people.activeId,
                                  onPressed: () =>
                                      people.switchProfile(profile.id),
                                  child: Center(child: Text(profile.name))))
                      ]),
                      const SizedBox(height: 16),
                      Expanded(
                          child: ListView(children: [
                        Text(
                            '质量偏好：${people.active.highRating ? '高评分优先' : '达到基本质量门槛'}'),
                        const SizedBox(height: 12),
                        Text('初始参考：${{
                          ...people.active.movieSeeds,
                          ...people.active.tvSeeds
                        }.join('、').isEmpty ? '暂无明确偏好' : {
                            ...people.active.movieSeeds,
                            ...people.active.tvSeeds
                          }.join('、')}'),
                        const SizedBox(height: 12),
                        Text(learned.isEmpty
                            ? '还没有足够的实际观看数据；初始偏好仅作为参考。'
                            : '近期学习到：${learned.take(8).map((e) => e.key).join('、')}'),
                        const SizedBox(height: 12),
                        const Text(
                            '随着有效观看逐渐增加，真实行为会比初始参考更重要。这里只统计能够实际观察到的影视播放。',
                            style: TextStyle(color: Colors.white54)),
                      ])),
                      TvTile(
                          onPressed: () => showDialog(
                              context: context,
                              builder: (_) => ProfilePreferences(
                                  people: people, profile: people.active)),
                          child: const Padding(
                              padding: EdgeInsets.all(12),
                              child: Center(child: Text('修改兴趣偏好')))),
                      const SizedBox(height: 10),
                      Row(children: [
                        Expanded(
                            child: TvTile(
                                onPressed: () async {
                                  final confirmed = await showDialog<bool>(
                                      context: context,
                                      builder: (ctx) => AlertDialog(
                                              title: Text(
                                                  '重置${people.active.name}的本地观看与推荐数据？'),
                                              content: const Text(
                                                  '会清除该用户的观看记录、已看标记、不感兴趣和推荐学习；其他用户保留。'),
                                              actions: [
                                                TextButton(
                                                    onPressed: () =>
                                                        Navigator.pop(
                                                            ctx, false),
                                                    child: const Text('取消')),
                                                TextButton(
                                                    onPressed: () =>
                                                        Navigator.pop(
                                                            ctx, true),
                                                    child: const Text('重置'))
                                              ]));
                                  if (confirmed == true) {
                                    await people.resetLearning();
                                    if (context.mounted)
                                      await showDialog(
                                          context: context,
                                          builder: (_) => ProfilePreferences(
                                              people: people,
                                              profile: people.active));
                                  }
                                },
                                child: const Padding(
                                    padding: EdgeInsets.all(12),
                                    child: Center(child: Text('重置该用户的数据'))))),
                        const SizedBox(width: 12),
                        SizedBox(
                            width: 100,
                            child: TvTile(
                                onPressed: () => Navigator.pop(context),
                                child: const Padding(
                                    padding: EdgeInsets.all(12),
                                    child: Center(child: Text('返回')))))
                      ]),
                    ]))));
  }
}
