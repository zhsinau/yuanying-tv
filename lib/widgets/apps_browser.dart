import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';
import '../models/app.dart';
import '../providers/apps_service.dart';
import '../providers/personalization.dart';
import 'discovery_widgets.dart';
import 'tv_tile.dart';
import 'dock_editor.dart';
import 'app_presentation.dart';
import 'package:flutter_svg/flutter_svg.dart';

class AppIcon extends StatefulWidget {
  final App app;
  final double size;
  const AppIcon({super.key, required this.app, this.size = 44});
  @override
  State<AppIcon> createState() => _AppIconState();
}

class _AppIconState extends State<AppIcon> {
  late Future<Uint8List> _icon;
  @override
  void initState() {
    super.initState();
    _icon = context.read<AppsService>().getAppIcon(widget.app.packageName);
  }

  @override
  void didUpdateWidget(AppIcon oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.app.packageName != widget.app.packageName)
      _icon = context.read<AppsService>().getAppIcon(widget.app.packageName);
  }

  @override
  Widget build(BuildContext context) => SizedBox(
      width: widget.size,
      height: widget.size,
      child: widget.app.packageName == filmLibraryPackage
          ? SvgPicture.asset('assets/film-library.svg')
          : FutureBuilder<Uint8List>(
              future: _icon,
              builder: (context, snapshot) {
                if (snapshot.hasData && snapshot.data!.isNotEmpty) {
                  return Image.memory(snapshot.data!,
                      cacheWidth: 128,
                      errorBuilder: (_, __, ___) =>
                          const Icon(Icons.android, size: 36));
                }
                return const Icon(Icons.android,
                    size: 36, color: Colors.white60);
              }));
}

Future<void> launchFromHome(BuildContext context, App app) async {
  try {
    if (app.packageName == filmLibraryPackage) {
      try {
        final observer = context.read<Personalization>();
        await observer.observe(0, null, profileId: observer.activeId);
      } on ProviderNotFoundException catch (_) {}
    }
    await context.read<AppsService>().launchApp(app);
  } on PlatformException {
    if (context.mounted)
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text(homeText(context, '无法打开 ${displayAppName(app)}',
              'Cannot open ${displayAppName(app)}'))));
  }
}

class AppsBrowser extends StatelessWidget {
  const AppsBrowser({super.key});
  @override
  Widget build(BuildContext context) {
    final apps = context.select<AppsService, List<App>>(
        (service) => service.applications.where((app) => !app.hidden).toList());
    return Dialog.fullscreen(
        backgroundColor: const Color(0xFF12151C),
        child: SafeArea(
          child: Padding(
              padding: const EdgeInsets.all(20),
              child: Column(children: [
                Row(children: [
                  Text(homeText(context, '全部应用', 'All apps'),
                      style: const TextStyle(
                          fontSize: 28, fontWeight: FontWeight.w600)),
                  const SizedBox(width: 14),
                  Text('${apps.length}',
                      style:
                          const TextStyle(color: Colors.white38, fontSize: 18)),
                  const Spacer(),
                  SizedBox(
                      width: 140,
                      child: TvTile(
                          onPressed: () => showDialog(
                              context: context,
                              builder: (_) => const DockEditor()),
                          child: Padding(
                              padding: const EdgeInsets.all(12),
                              child: Center(
                                  child: Text(homeText(
                                      context, '编辑 Dock', 'Edit Dock')))))),
                  const SizedBox(width: 12),
                  SizedBox(
                      width: 110,
                      child: TvTile(
                          autofocus: apps.isEmpty,
                          onPressed: () => Navigator.pop(context),
                          child: Padding(
                              padding: const EdgeInsets.all(12),
                              child: Center(
                                  child:
                                      Text(homeText(context, '返回', 'Back')))))),
                ]),
                const SizedBox(height: 14),
                Expanded(
                    child: apps.isEmpty
                        ? Center(
                            child: Text(homeText(
                                context, '没有可显示的应用', 'No visible apps')))
                        : GridView.builder(
                            gridDelegate:
                                SliverGridDelegateWithFixedCrossAxisCount(
                                    crossAxisCount:
                                        ((MediaQuery.sizeOf(context).width -
                                                    40) /
                                                145)
                                            .floor()
                                            .clamp(4, 10),
                                    mainAxisExtent: 120,
                                    crossAxisSpacing: 10,
                                    mainAxisSpacing: 12),
                            itemCount: apps.length,
                            itemBuilder: (context, index) {
                              final app = apps[index];
                              return TvTile(
                                  key: ValueKey(app.packageName),
                                  chrome: false,
                                  enlarge: true,
                                  focusScale: 1.12,
                                  autofocus: index == 0,
                                  onPressed: () => launchFromHome(context, app),
                                  onLongPress: () => showDialog(
                                      context: context,
                                      builder: (_) => const DockEditor()),
                                  child: Padding(
                                      padding: const EdgeInsets.all(8),
                                      child: Column(
                                          mainAxisAlignment:
                                              MainAxisAlignment.center,
                                          children: [
                                            AppIcon(app: app, size: 68),
                                            const SizedBox(height: 8),
                                            Text(displayAppName(app),
                                                maxLines: 1,
                                                overflow: TextOverflow.ellipsis,
                                                style: const TextStyle(
                                                    fontSize: 17)),
                                          ])));
                            })),
              ])),
        ));
  }
}
