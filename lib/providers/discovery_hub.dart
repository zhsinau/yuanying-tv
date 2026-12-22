import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../models/provider_catalog.dart';
import '../models/content_item.dart';
import 'discovery_service.dart';
import 'bilibili_feed.dart';
import 'douban_feed.dart';
import 'content_feed.dart';
import 'bilibili_handoff.dart';

class DiscoveryHub extends ChangeNotifier {
  final SharedPreferences preferences;
  final ContentFeed douban;
  final ContentFeed bilibili;
  BilibiliHandoff? _bilibiliHandoff;
  BilibiliHandoff get bilibiliHandoff =>
      _bilibiliHandoff ??= BilibiliHandoff(bilibili.storage);
  DiscoveryHub(this.preferences, {ContentFeed? douban, ContentFeed? bilibili})
      : douban = douban ?? ContentFeed(DoubanFeedApi(), daily: true),
        bilibili = bilibili ?? ContentFeed(BilibiliFeedApi()) {
    this
        .douban
        .setEnabled(preferences.getBool('discovery.enabled.douban') ?? true);
    this
        .bilibili
        .setEnabled(preferences.getBool('discovery.enabled.bilibili') ?? true);
  }
  static const _bilibiliVisible = 'home.bilibili.visible';
  static bool bilibiliVisibleIn(SharedPreferences preferences) =>
      preferences.getBool(_bilibiliVisible) ?? true;
  /// Whether the home rail shows the B站 page. On unless turned off.
  bool get bilibiliVisible => bilibiliVisibleIn(preferences);
  Future<void> showBilibili(bool value) async {
    if (!await preferences.setBool(_bilibiliVisible, value)) {
      throw StateError('Could not save the B站 setting');
    }
    notifyListeners();
  }

  ProviderMenu menu(String provider) =>
      provider == 'douban' ? doubanMenu : bilibiliMenu;
  ContentFeed feed(String provider) => provider == 'douban' ? douban : bilibili;
  List<ProviderColumn> columns(String provider) =>
      menu(provider).read(preferences);
  Future<void> saveColumns(String provider, List<String> ids) async {
    await menu(provider).save(preferences, ids);
    notifyListeners();
  }

  Future<void> enable(String provider, bool value) async {
    if (!await preferences.setBool('discovery.enabled.$provider', value)) {
      throw StateError('Could not save provider setting');
    }
    feed(provider).setEnabled(value);
    notifyListeners();
  }

  Map<String, String> filters(String provider) {
    final result = <String, String>{};
    for (final key in ['type', 'genre', 'region', 'era', 'score', 'sort']) {
      if (provider == 'bilibili' && key != 'sort') continue;
      final value = preferences.getString('discovery.filter.$provider.$key');
      if (value != null) result[key] = value;
    }
    return result;
  }

  Future<void> saveFilters(String provider, Map<String, String> filters) async {
    for (final entry in filters.entries) {
      await preferences.setString(
          'discovery.filter.$provider.${entry.key}', entry.value);
    }
  }

  Future<ContentItem> detail(
      String provider, ContentItem item, DiscoveryService tmdb) async {
    final owner = item.originProvider ?? provider;
    final service = feed(owner);
    final key = 'detail:${item.key}';
    final cache = await service.storage.read(owner, key);
    ContentItem? cached;
    try {
      if (cache != null) {
        cached = ContentItem.fromJson(Map<String, dynamic>.from(cache['item']));
        final saved = DateTime.parse(cache['saved']);
        if (DateTime.now().difference(saved) < const Duration(days: 7))
          return owner == 'douban'
              ? item.fillMissing(cached).nativeRatingsOnly()
              : item.fillMissing(cached);
      }
    } catch (_) {}
    ContentItem native;
    try {
      native = (await service.api.detail(item)).fillMissing(item);
    } catch (_) {
      final fallback = cached == null ? item : item.fillMissing(cached);
      return owner == 'douban' ? fallback.nativeRatingsOnly() : fallback;
    }
    final result = owner == 'douban'
        ? native.nativeRatingsOnly()
        : await tmdb.enrich(native);
    try {
      await service.storage.write(owner, key, {
        'saved': DateTime.now().toIso8601String(),
        'item': result.toJson(),
      });
    } catch (_) {}
    return result;
  }

  @override
  void dispose() {
    _bilibiliHandoff?.dispose();
    douban.dispose();
    bilibili.dispose();
    super.dispose();
  }
}
