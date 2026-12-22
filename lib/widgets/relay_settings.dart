import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import '../playback/playback_controller.dart';
import '../playback/quark_relay.dart';
import '../playback/resource.dart';
import '../providers/credential_pairing.dart';
import '../providers/discovery_service.dart' show DiscoveryFailure;
import 'service_config_dialog.dart';
import 'tv_tile.dart';
import 'ui_style.dart';

/// 账号与服务 > Cloudflare 加速: the user's own Worker, or none.
class RelaySettings extends StatefulWidget {
  const RelaySettings({super.key});
  static const form = PairingForm(
      title: 'Cloudflare 加速',
      intro: '填写你自己的 Cloudflare Worker 地址和访问密钥。',
      invalid: '地址或密钥不对，请检查后重试。',
      fields: [
        PairingField('host', 'Worker 地址（例如 xxx.workers.dev）'),
        PairingField('token', '访问密钥', secret: true),
      ]);
  @override
  State<RelaySettings> createState() => _RelaySettingsState();
}

class _RelaySettingsState extends State<RelaySettings> {
  String? _error;

  Future<void> _save(Map<String, String> values) async {
    final quark = context.read<PlaybackController>().quark;
    final host = QuarkRelay.parseHost(values['host']!);
    final token = values['token']!;
    if (host == null || token.contains(RegExp(r'\s'))) {
      throw const DiscoveryFailure('credentials');
    }
    try {
      await QuarkRelay.verify(quark.transport, host, token);
    } on PlaybackFailure catch (e) {
      throw DiscoveryFailure(
          const ['RELAY_FAILED', 'AUTH_REQUIRED'].contains(e.kind) ? 'credentials' : 'network');
    }
    await quark.relay.configure(host, token);
  }

  Future<void> _toggle(QuarkRelay relay) async {
    try {
      await relay.setEnabled(!relay.enabled);
      _error = null;
    } catch (_) {
      _error = '保存失败，原设置保留';
    }
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final relay = context.read<PlaybackController>().quark.relay;
    return ServiceConfigDialog(
        id: 'relay',
        title: 'Cloudflare 加速（可选）',
        intro: '手机或电脑与电视连接同一 Wi-Fi，扫码或打开以下地址，填写 Worker 地址和访问密钥。',
        form: RelaySettings.form,
        save: _save,
        disconnect: relay.configured ? relay.clear : null,
        header: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          const Text('在海外查询夸克分享较慢时，可以经你自己的 Cloudflare Worker 加速。不填或关闭时直接连接夸克。夸克登录信息不会发给它。',
              style: UiStyle.settingsAuxiliary),
          if (relay.configured) ...[
            const SizedBox(height: 10),
            TvTile(
                onPressed: () => _toggle(relay),
                child: Padding(
                    padding: const EdgeInsets.all(12),
                    child: Row(children: [
                      Expanded(child: Text(relay.host)),
                      Text(relay.enabled ? '已启用' : '已关闭'),
                    ]))),
          ],
          if (_error != null)
            Text(_error!, style: const TextStyle(color: Colors.amber)),
        ]));
  }
}
