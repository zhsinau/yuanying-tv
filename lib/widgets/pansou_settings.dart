import 'package:flutter/material.dart';
import '../playback/frozen_movie_sources.dart';
import '../playback/pansou_servers.dart';
import '../playback/pooled_transport.dart';
import '../providers/credential_pairing.dart';
import '../providers/discovery_service.dart' show DiscoveryFailure;
import 'service_config_dialog.dart';
import 'tv_tile.dart';
import 'ui_style.dart';

/// 账号与服务 > PanSou 搜索服务器: the search servers the user entered.
class PanSouSettings extends StatelessWidget {
  const PanSouSettings({super.key});
  static const form = PairingForm(
      title: 'PanSou 搜索服务器',
      intro: '填写 PanSou 服务器地址。一次可以填多个，用空格隔开，会加到已有的地址后面。',
      invalid: '没有保存：填写的地址里没有一个返回 PanSou 的搜索结果。请检查地址，公开的服务器也可以过一会儿再试。',
      fields: [PairingField('address', '服务器地址（例如 http://192.168.1.10:8888）')]);

  /// Adds every address that answers. Public servers fail often, so one that
  /// does not answer must not keep the others from being saved.
  static Future<void> save(Map<String, String> values,
      {PooledJsonTransport? transport}) async {
    final addresses = PanSouServers.parseAll(values['address']!);
    if (addresses == null) throw const DiscoveryFailure('credentials');
    final client =
        transport ?? PooledJsonTransport(timeout: const Duration(seconds: 15));
    try {
      final answered = await Future.wait([
        for (final address in addresses)
          PanSouServers.verify(client, address)
              .then<Uri?>((_) => address, onError: (_) => null)
      ]);
      final working = answered.nonNulls.toList();
      if (working.isEmpty) throw const DiscoveryFailure('credentials');
      await FrozenMovieSources.panSou.add(working);
    } finally {
      client.close();
    }
  }

  @override
  Widget build(BuildContext context) {
    final servers = FrozenMovieSources.panSou;
    return ServiceConfigDialog(
        id: 'pansou',
        title: 'PanSou 搜索服务器',
        intro: '手机或电脑与电视连接同一 Wi-Fi，扫码或打开以下地址，填写服务器地址。',
        form: form,
        save: save,
        disconnect:
            servers.configured ? () => servers.configure(const []) : null,
        header: Text(
            FrozenMovieSources.hasExtra
                ? 'PanSou 是开源的网盘搜索程序。可以把自己搭的，或别人公开的 PanSou 服务器加为搜索来源，能填多个。不填也能正常搜索。'
                : '本应用不自带搜索网站。PanSou 是开源的网盘搜索程序，填写自己搭的，或别人公开的 PanSou 服务器地址后，就能搜索夸克网盘里的影视资源。可以填多个，会同时搜索。目前只支持不需要登录的 PanSou 地址。',
            style: UiStyle.settingsAuxiliary),
        footer: servers.configured ? const _Servers() : null);
  }
}

class _Servers extends StatefulWidget {
  const _Servers();
  @override
  State<_Servers> createState() => _ServersState();
}

class _ServersState extends State<_Servers> {
  @override
  Widget build(BuildContext context) {
    final servers = FrozenMovieSources.panSou;
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      const Text('已添加的服务器（按确认键删除）', style: UiStyle.settingsAuxiliary),
      for (final address in servers.addresses)
        Padding(
            padding: const EdgeInsets.only(top: 8),
            child: TvTile(
                key: ValueKey(address),
                onPressed: () async {
                  await servers.remove(address);
                  if (mounted) setState(() {});
                },
                child: Padding(
                    padding: const EdgeInsets.all(12),
                    child: Row(children: [
                      Expanded(child: Text('$address')),
                      const Icon(Icons.delete_outline),
                    ])))),
    ]);
  }
}
