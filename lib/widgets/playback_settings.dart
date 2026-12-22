import 'ui_style.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import '../playback/playback_controller.dart';
import 'tv_tile.dart';
import '../playback/quality_preference.dart';
import 'full_play_experiment_dialog.dart';

class PlaybackSettings extends StatefulWidget {
  const PlaybackSettings({super.key});
  @override
  State<PlaybackSettings> createState() => _PlaybackSettingsState();
}

class _PlaybackSettingsState extends State<PlaybackSettings> {
  @override
  Widget build(BuildContext context) {
    final service = context.watch<PlaybackController>();
    return Dialog(
        child: SizedBox(
            width: 640,
            child: SingleChildScrollView(
                child: Padding(
                    padding: const EdgeInsets.all(24),
                    child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          const Text('画质与播放器', style: TextStyle(fontSize: UiStyle.settingsTitleSize)),
                          if (const bool.fromEnvironment('VIDEO_FULL_PLAY_EXPERIMENT'))
                            TvTile(onPressed:()=>showDialog<void>(context:context,
                              builder:(_)=>FullPlayExperimentDialog(resolver:service.quark)),
                              child:const Padding(padding:EdgeInsets.all(12),child:Text('临时：正常播放接口实测'))),
                          const SizedBox(height: 16),
                          const Text('画质偏好（只影响这台设备）'),
                          Wrap(spacing: 8, runSpacing: 8, children: [
                            for (final mode in QualityMode.values)
                              ChoiceChip(
                                  label: Text(QualityPreference.label[mode]!),
                                  selected: QualityPreference.mode == mode,
                                  onSelected: (_) async {
                                    await QualityPreference.save(service.preferences, mode);
                                    if (mounted) setState(() {});
                                  })
                          ]),
                          const Padding(
                              padding: EdgeInsets.only(top: 4),
                              child: Text('之后的搜索和准备按此挑选版本。',
                                  style: TextStyle(fontSize: 13, color: Colors.white54))),
                          const SizedBox(height: 16),
                          if (const bool.fromEnvironment('LTV_NUVIO_TEST'))
                            const Text('内置 Nuvio 播放器\n连接数与缓冲根据播放需求自动调整。')
                          else ...[
                          const Text('播放器'),
                          Wrap(spacing: 8, children: [
                            for (final target in [PlaybackController.officialPlayer, PlaybackController.experimentalPlayer])
                              ChoiceChip(
                                label: Text(target == PlaybackController.officialPlayer ? 'Just Player 官方版' : 'Just Player LTv 实验版'),
                                selected: service.playerPackage == target,
                                onSelected: (_) => service.setPlayerPackage(target),
                              )
                          ]),
                          const SizedBox(height: 16),
                          const Text('播放并发'),
                          Wrap(spacing: 8, children: [
                            for (final value in <int?>[null, 8, 16, 24, 32])
                              ChoiceChip(
                                  label:
                                      Text(value == null ? 'Auto' : '$value'),
                                  selected: service.preferences
                                          .getInt('playback.workers') ==
                                      value,
                                  onSelected: (_) => service.setWorkers(value))
                          ]),
                          const SizedBox(height: 16),
                          const Text('播放缓存'),
                          Wrap(spacing: 8, children: [
                            for (final value in <int?>[
                              null,
                              256,
                              512,
                              1024,
                              2048
                            ])
                              ChoiceChip(
                                  label: Text(value == null
                                      ? 'Auto'
                                      : value < 1024
                                          ? '${value}MB'
                                          : '${value ~/ 1024}GB'),
                                  selected: service.preferences
                                          .getInt('playback.cacheMB') ==
                                      value,
                                  onSelected: (_) => service.setCacheMB(value))
                          ]),
                          const SizedBox(height: 16),
                          ],
                          const SizedBox(height: 12),
                          TextButton(
                              onPressed: () => Navigator.pop(context),
                              child: const Text('返回')),
                        ])))));
  }
}
