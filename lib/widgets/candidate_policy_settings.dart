import 'ui_style.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../playback/candidate_display_policy.dart';
import 'tv_tile.dart';

class CandidatePolicySettings extends StatefulWidget {
  const CandidatePolicySettings({super.key});
  @override
  State<CandidatePolicySettings> createState() =>
      _CandidatePolicySettingsState();
}

class _CandidatePolicySettingsState extends State<CandidatePolicySettings> {
  @override
  Widget build(BuildContext context) {
    final prefs = context.read<SharedPreferences>();
    return Dialog(
        child: SizedBox(
            width: 500,
            height: 320,
            child: Padding(
                padding: const EdgeInsets.all(20),
                child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      const Text('搜索与资源', style: TextStyle(fontSize: UiStyle.settingsTitleSize)),
                      const Text('仅调整手动浏览候选，不改变自动选源或播放验证',
                          style:
                              TextStyle(color: Colors.white54, fontSize: UiStyle.settingsAuxiliarySize)),
                      const SizedBox(height: 12),
                      for (final pair in [
                        ('movie', '电影'),
                        ('tv', '电视剧'),
                        ('variety', '综艺')
                      ])
                        Padding(
                            padding: const EdgeInsets.only(bottom: 8),
                            child: TvTile(
                                autofocus: pair.$1 == 'movie',
                                onPressed: () async {
                                  final selected =
                                      await showDialog<CandidateDisplayPreset>(
                                          context: context,
                                          builder: (ctx) => Dialog(
                                              child: Padding(
                                                  padding:
                                                      const EdgeInsets.all(20),
                                                  child: Column(
                                                      mainAxisSize:
                                                          MainAxisSize.min,
                                                      children: [
                                                        for (final p
                                                            in CandidateDisplayPreset
                                                                .values)
                                                          Padding(
                                                              padding:
                                                                  const EdgeInsets.all(
                                                                      5),
                                                              child: TvTile(
                                                                  autofocus: p ==
                                                                      CandidateDisplayPreferences.load(
                                                                          prefs,
                                                                          pair
                                                                              .$1),
                                                                  selected: p ==
                                                                      CandidateDisplayPreferences.load(
                                                                          prefs,
                                                                          pair
                                                                              .$1),
                                                                  onPressed: () =>
                                                                      Navigator.pop(
                                                                          ctx, p),
                                                                  child: Padding(
                                                                      padding:
                                                                          const EdgeInsets.all(12),
                                                                      child: Text(p.label))))
                                                      ]))));
                                  if (selected != null) {
                                    await CandidateDisplayPreferences.save(
                                        prefs, pair.$1, selected);
                                    if (mounted) setState(() {});
                                  }
                                },
                                child: Padding(
                                    padding: const EdgeInsets.all(12),
                                    child: Text(
                                        '${pair.$2}疑似资源     ${CandidateDisplayPreferences.load(prefs, pair.$1).label}  ›')))),
                      TvTile(
                          onPressed: () => Navigator.pop(context),
                          child: const Padding(
                              padding: EdgeInsets.all(10),
                              child: Center(child: Text('返回'))))
                    ]))));
  }
}
