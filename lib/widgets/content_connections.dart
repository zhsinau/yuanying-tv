import 'ui_style.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import '../providers/bilibili_recommendations.dart';
import 'tv_tile.dart';

String recommendationStatus(String status) => switch (status) {
      'loading' => '正在检查电视推荐',
      'ready' => '已读取云视听小电视发布的推荐',
      'not_installed' => '未检测到云视听小电视',
      'permission_required' => '需要允许读取电视推荐列表',
      'permission_denied' => '电视系统未允许读取应用推荐',
      'permission_unavailable' => '电视系统未提供推荐读取权限',
      'permission_restricted' => '电视系统限制了推荐读取权限',
      'programs_hidden' => '已读取推荐，但系统标记为不可显示',
      'no_programs' => '尚未读取到云视听小电视的公开推荐',
      'unsupported' => '当前系统不支持 Android TV 预览频道',
      _ => '电视推荐接口暂不可用',
    };

class ContentConnections extends StatelessWidget {
  const ContentConnections({super.key});
  @override
  Widget build(BuildContext context) => Dialog(
          child: SizedBox(
        width: 640,
        height: MediaQuery.sizeOf(context).height * 0.85,
        child: Padding(
            padding: const EdgeInsets.all(24),
            child: Consumer<BilibiliRecommendations>(
                builder: (context, service, _) {
              final needsPermission = [
                'permission_required',
                'permission_denied',
                'permission_unavailable',
                'permission_restricted'
              ].contains(service.status);
              final busy = service.loading || service.requestingPermission;
              final data = service.diagnostics;
              return Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text('内容连接状态', style: TextStyle(fontSize: UiStyle.settingsTitleSize)),
                    const SizedBox(height: 16),
                    Expanded(
                        child: SingleChildScrollView(
                            child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                          Text(recommendationStatus(service.status),
                              style: const TextStyle(fontSize: UiStyle.settingsBodySize)),
                          const SizedBox(height: 8),
                          Text(
                              '公开频道 ${service.channels.length} · 可显示推荐 ${service.programs.length}',
                              style: const TextStyle(color: Colors.white54)),
                          if (data.isNotEmpty)
                            Padding(
                                padding: const EdgeInsets.only(top: 12),
                                child: Text(
                                    [
                                      'Android API ${data['sdk'] ?? '—'}',
                                      '推荐接口：${data['providerPresent'] == true ? '存在' : '未检测到'}',
                                      '读取权限：${data['permissionGranted'] == true ? '已允许' : '未允许'}',
                                      '应用公开的推荐：${data['publishedPrograms'] ?? 0} · 隐藏：${data['hiddenPrograms'] ?? 0}',
                                      if (data['queryError'] != null)
                                        '接口返回：${data['queryError']}',
                                    ].join('\n'),
                                    style: const TextStyle(
                                        fontSize: UiStyle.settingsBodySize,
                                        height: 1.5,
                                        color: Colors.white54))),
                          const SizedBox(height: 14),
                          Text(
                              service.status == 'no_programs'
                                  ? '已允许读取，但目前没有可显示的数据。可以先正常使用云视听小电视，再返回重新检查；这并不能保证该版本会发布标准电视推荐。'
                                  : '这里只读取云视听小电视发布的标准电视推荐。是否提供推荐，取决于电视系统及应用版本。',
                              style: const TextStyle(
                                  fontSize: UiStyle.settingsBodySize,
                                  height: 1.4,
                                  color: Colors.white70)),
                          if (service.permissionMessage != null)
                            Padding(
                                padding: const EdgeInsets.only(top: 14),
                                child: Text(service.permissionMessage!,
                                    key: const ValueKey(
                                        'recommendation-permission-result'),
                                    style: const TextStyle(
                                        fontSize: UiStyle.settingsBodySize,
                                        height: 1.4,
                                        color: Colors.orangeAccent))),
                        ]))),
                    const SizedBox(height: 16),
                    Row(children: [
                      Expanded(
                          child: TvTile(
                              autofocus: true,
                              onPressed: () {
                                if (busy) return;
                                if (needsPermission)
                                  service.requestPermission();
                                else
                                  service.refresh();
                              },
                              child: Padding(
                                  padding: const EdgeInsets.all(12),
                                  child: Center(
                                      child: Text(busy
                                          ? '正在检查…'
                                          : needsPermission
                                              ? '允许读取推荐'
                                              : '重新检查'))))),
                      const SizedBox(width: 12),
                      Expanded(
                          child: TvTile(
                              onPressed: () => Navigator.pop(context),
                              child: const Padding(
                                  padding: EdgeInsets.all(12),
                                  child: Center(child: Text('返回'))))),
                    ]),
                    if (needsPermission) ...[
                      const SizedBox(height: 10),
                      SizedBox(
                          width: double.infinity,
                          child: TvTile(
                              onPressed: () async {
                                final opened =
                                    await service.openPermissionSettings();
                                if (!opened && context.mounted)
                                  ScaffoldMessenger.of(context).showSnackBar(
                                      const SnackBar(
                                          content: Text('电视未提供此应用的系统设置入口')));
                              },
                              child: const Padding(
                                  padding: EdgeInsets.all(10),
                                  child: Center(child: Text('查看此桌面的系统权限设置'))))),
                    ],
                  ]);
            })),
      ));
}
