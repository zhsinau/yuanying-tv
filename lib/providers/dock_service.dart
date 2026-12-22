import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../models/app.dart';

class DockService extends ChangeNotifier {
  final SharedPreferences preferences;
  static const maxApps = 6;
  static const _key = 'minimal_home_dock_packages_v1';
  List<String>? _packages;
  DockService(this.preferences) : _packages = preferences.getStringList(_key);

  List<App> apps(List<App> installed) {
    final visible = installed.where((app) => !app.hidden).toList();
    if (_packages == null) {
      final used = <String>{};
      final defaults = <App>[];
      for (final query in [
        ['fongmi', '蜂蜜', '影视'],
        ['bilibili', '哔哩', 'bili'],
        ['youtube'],
        ['prime', 'amazonvideo'],
      ]) {
        for (final app in visible) {
          final text = '${app.packageName} ${app.name}'.toLowerCase();
          if (!used.contains(app.packageName) && query.any(text.contains)) {
            defaults.add(app);
            used.add(app.packageName);
            break;
          }
        }
      }
      return defaults;
    }
    final byPackage = {for (final app in visible) app.packageName: app};
    return _packages!
        .where(byPackage.containsKey)
        .map((name) => byPackage[name]!)
        .toList();
  }

  Future<void> save(List<String> packages) async {
    final unique = packages.toSet().toList();
    if (unique.length > maxApps) throw ArgumentError('Dock supports at most $maxApps apps');
    await preferences.setStringList(_key, unique);
    _packages = unique;
    notifyListeners();
  }
}
