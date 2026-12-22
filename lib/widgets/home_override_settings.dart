import 'ui_style.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:provider/provider.dart';
import '../app_identity.dart';
import '../flauncher_channel.dart';
import '../providers/apps_service.dart';
import '../providers/launcher_state.dart';
import 'tv_tile.dart';

class HomeOverrideSettings extends StatefulWidget {
  const HomeOverrideSettings({super.key});
  @override
  State<HomeOverrideSettings> createState() => _HomeOverrideSettingsState();
}

class _HomeOverrideSettingsState extends State<HomeOverrideSettings>
    with WidgetsBindingObserver {
  static const channel = MethodChannel('me.efesser.flauncher/method');
  bool _enabled = false, _ready = false, _busy = false, _default = false;
  String? _error;
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _read();
  }

  Future<void> _readDefault() async {
    try {
      final state = context.read<LauncherState>();
      await state.refresh(context.read<AppsService>());
      if (mounted) setState(() => _default = state.isDefaultLauncher);
    } catch (_) {}
  }

  Future<void> _read() async {
    _readDefault();
    try {
      final state = await channel
          .invokeMapMethod<String, dynamic>('getHomeOverrideState');
      if (mounted)
        setState(() {
          _enabled =
              state?['requested'] == true && state?['serviceEnabled'] == true;
          _ready = true;
        });
    } catch (_) {
      if (mounted)
        setState(() {
          _ready = true;
          _error = '无法读取 HOME 覆盖状态';
        });
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) _read();
  }

  Future<void> _toggle() async {
    if (!_ready || _busy) return;
    _busy = true;
    try {
      final enabled = !_enabled;
      await channel
          .invokeMethod<void>('setHomeOverrideEnabled', {'enabled': enabled});
      if (enabled) {
        final opened =
            await channel.invokeMethod<bool>('requestAccessibilityPermission');
        if (opened != true) {
          final name = (await PackageInfo.fromPlatform()).packageName;
          if (mounted)
            setState(() => _error =
                '这台设备打不开无障碍设置。可以用电脑通过 ADB 开启：\nadb shell settings put secure enabled_accessibility_services $name/com.leanbitlab.ltvL.LauncherAccessibilityService');
        }
      }
      await _read();
    } catch (_) {
      if (mounted) setState(() => _error = '操作未完成，请通过系统无障碍设置开启或关闭服务');
    } finally {
      _busy = false;
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Dialog(
      child: Padding(
          padding: const EdgeInsets.all(24),
          child: SizedBox(
              width: 480,
              child: Column(mainAxisSize: MainAxisSize.min, children: [
                const Text('HOME 键与默认桌面', style: TextStyle(fontSize: UiStyle.settingsTitleSize)),
                const SizedBox(height: 16),
                Text(!_ready
                    ? '正在检查…'
                    : 'HOME 键返回本桌面：${_enabled ? '已开启' : '已关闭'}\n系统默认桌面：${_default ? '是 $appName' : '不是 $appName'}'),
                const SizedBox(height: 12),
                const Text(
                    '开启后，遥控器 HOME 返回 $appName。需要在系统无障碍设置中手动开启 “$appName HOME 键”。冷启动仍可进入系统桌面。'),
                if (_error != null)
                  Text(_error!, style: const TextStyle(color: Colors.white60)),
                const SizedBox(height: 18),
                SizedBox(
                    height: 48,
                    width: double.infinity,
                    child: TvTile(
                        autofocus: true,
                        onPressed: _toggle,
                        child: Center(
                            child: Text(
                                _enabled ? '关闭覆盖并停止服务' : '开启覆盖 · 打开无障碍设置')))),
                const SizedBox(height: 10),
                SizedBox(
                    height: 44,
                    width: double.infinity,
                    child: TvTile(
                        onPressed: () =>
                            FLauncherChannel().openDefaultLauncherSettings(),
                        child: const Center(child: Text('选择系统默认桌面')))),
                const SizedBox(height: 10),
                SizedBox(
                    height: 44,
                    width: double.infinity,
                    child: TvTile(
                        onPressed: () => Navigator.pop(context),
                        child: const Center(child: Text('返回')))),
              ]))));
}
