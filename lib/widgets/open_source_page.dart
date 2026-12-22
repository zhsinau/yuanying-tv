import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../app_identity.dart';
import 'discovery_widgets.dart' show homeText;
import 'home_settings.dart' show SettingsMenu, SettingsRow;
import 'tv_tile.dart';
import 'ui_style.dart';

/// 系统 > 开源许可: what this app is based on, the no-warranty statement the
/// GPL asks for, and every licence text.
class OpenSourcePage extends StatelessWidget {
  const OpenSourcePage({super.key});

  static Future<List<String>> _asset(String name) async =>
      _paragraphs(await rootBundle.loadString(name));

  static Future<List<String>> _packages() async => [
        await for (final entry in LicenseRegistry.licenses) ...[
          entry.packages.join(', '),
          for (final p in entry.paragraphs) p.text,
        ]
      ];

  static List<String> _paragraphs(String text) => [
        for (final p in text.replaceAll('\r\n', '\n').split(RegExp(r'\n\s*\n')))
          if (p.trim().isNotEmpty) p.trimRight()
      ];

  @override
  Widget build(BuildContext context) {
    Future<void> show(String title, Future<List<String>> Function() text) =>
        showDialog<void>(
            context: context,
            builder: (_) => LicenceText(title: title, paragraphs: text()));
    return SettingsMenu(
        title: homeText(context, '开源许可', 'Open-source licences'),
        header: Text(
            homeText(
                context,
                '$appName 是自由软件，按 GPL-3.0 发布，改自 LTvLauncher（LeanBitLab）和 FLauncher（Étienne Fesser、osrosal），播放器部分来自 NuvioTV-Fork（ysosrs123），与它们没有官方关系。\n\n'
                    '本程序不提供任何担保，使用风险由你自己承担。你可以按 GPL-3.0 的条款修改和再分发它。',
                '$appNameLatin is free software under the GPL-3.0. It is a modified version of LTvLauncher (LeanBitLab) and FLauncher (Étienne Fesser, osrosal); the player comes from NuvioTV-Fork (ysosrs123). It is not affiliated with them.\n\n'
                    'It comes with ABSOLUTELY NO WARRANTY. You may change and redistribute it under the terms of the GPL-3.0.') +
                (appSource.isEmpty
                    ? ''
                    : '\n\n${homeText(context, '源代码', 'Source code')}：$appSource'),
            style: UiStyle.settingsAuxiliary),
        rows: (context) => [
              SettingsRow(
                  Icons.article_outlined,
                  homeText(context, 'GPL-3.0 全文', 'GPL-3.0 text'),
                  () => show('GPL-3.0', () => _asset('LICENSE'))),
              SettingsRow(
                  Icons.extension_outlined,
                  homeText(context, '第三方组件', 'Third-party notices'),
                  () => show(homeText(context, '第三方组件', 'Third-party notices'),
                      () => _asset('THIRD_PARTY_NOTICES.md'))),
              SettingsRow(
                  Icons.flutter_dash,
                  homeText(context, 'Flutter 与 Dart 组件', 'Flutter and Dart packages'),
                  () => show(
                      homeText(context, 'Flutter 与 Dart 组件', 'Flutter and Dart packages'),
                      _packages)),
            ]);
  }
}

/// A long text read with the remote: Up and Down scroll, Back closes.
class LicenceText extends StatefulWidget {
  final String title;
  final Future<List<String>> paragraphs;
  const LicenceText({super.key, required this.title, required this.paragraphs});
  @override
  State<LicenceText> createState() => _LicenceTextState();
}

class _LicenceTextState extends State<LicenceText> {
  final _scroll = ScrollController();
  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  KeyEventResult _move(LogicalKeyboardKey key) {
    final step = key == LogicalKeyboardKey.arrowDown
        ? 1
        : key == LogicalKeyboardKey.arrowUp
            ? -1
            : 0;
    if (step != 0 && _scroll.hasClients) {
      final at = _scroll.position;
      _scroll.animateTo(
          (at.pixels + step * at.viewportDimension * .8)
              .clamp(0, at.maxScrollExtent),
          duration: const Duration(milliseconds: 120),
          curve: Curves.easeOut);
    }
    return KeyEventResult.handled;
  }

  @override
  Widget build(BuildContext context) => Dialog(
      insetPadding: const EdgeInsets.all(24),
      child: SizedBox(
          width: 760,
          child: Padding(
              padding: const EdgeInsets.all(22),
              child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Text(widget.title,
                        style: const TextStyle(fontSize: UiStyle.settingsTitleSize)),
                    const SizedBox(height: 12),
                    Expanded(
                        child: FutureBuilder<List<String>>(
                            future: widget.paragraphs,
                            builder: (context, text) => ListView.builder(
                                controller: _scroll,
                                itemCount: text.data?.length ?? 0,
                                itemBuilder: (_, i) => Padding(
                                    padding: const EdgeInsets.only(bottom: 10),
                                    child: Text(text.data![i],
                                        style: UiStyle.settingsAuxiliary))))),
                    const SizedBox(height: 10),
                    TvTile(
                        autofocus: true,
                        onDirection: _move,
                        onPressed: () => Navigator.pop(context),
                        child: Padding(
                            padding: const EdgeInsets.all(10),
                            child: Center(
                                child: Text(homeText(context, '上下键翻页，按确定返回',
                                    'Up and Down scroll, OK closes'))))),
                  ]))));
}
