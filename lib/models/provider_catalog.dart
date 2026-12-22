import 'package:shared_preferences/shared_preferences.dart';

/// Only entries backed by an implemented native endpoint belong in this list.
class ProviderColumn {
  final String id;
  final String title;
  const ProviderColumn(this.id, this.title);
}

class ProviderMenu {
  final String provider;
  final List<ProviderColumn> supported;
  final List<String> defaults;
  const ProviderMenu(this.provider, this.supported, this.defaults);

  String get storageKey => 'discovery.columns.v1.$provider';

  List<ProviderColumn> read(SharedPreferences preferences) {
    final saved = preferences.getStringList(storageKey);
    final ids = saved ?? defaults;
    final seen = <String>{};
    final result = <ProviderColumn>[];
    for (final id in ids) {
      for (final column in supported) {
        if (column.id == id && seen.add(id)) result.add(column);
      }
    }
    // Removed/unsupported entries from an older version must not strand focus.
    return result.isEmpty
        ? supported.where((column) => defaults.contains(column.id)).toList()
        : result;
  }

  Future<void> save(SharedPreferences preferences, List<String> ids) async {
    final valid = supported.map((column) => column.id).toSet();
    final selected = <String>[];
    for (final id in ids) {
      if (valid.contains(id) && !selected.contains(id)) selected.add(id);
    }
    if (selected.isEmpty) throw ArgumentError('Keep at least one column');
    if (!await preferences.setStringList(storageKey, selected)) {
      throw StateError('Could not save columns');
    }
  }
}
