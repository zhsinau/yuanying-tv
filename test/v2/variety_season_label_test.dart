import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:flauncher/models/content_item.dart';
import 'package:flauncher/playback/episode_binding.dart';
import 'package:flauncher/playback/movie_watch_state.dart';
import 'package:flauncher/playback/pansou.dart';
import 'package:flauncher/playback/quark_workspace.dart';
import 'package:flauncher/playback/resource.dart';
import 'package:flauncher/playback/search_provider.dart';
import 'package:flauncher/playback/smart_preparation.dart';
import 'package:flauncher/playback/smart_preparation_service.dart';
import 'smart_prepare_integration_test.dart' as base;
import 'final_resolver_test.dart' as f;

const show = ContentItem(
    id: 'douban:37814472', title: '五十公里桃花坞6', date: '2026',
    overview: '', isTv: true, kind: 'variety');

/// Shares from a base-title search: other seasons are labelled the Douban way.
class Shares implements SearchProvider {
  static const labels = {
    's5': '五十公里桃花坞5 第3期',
    'sixcn': '五十公里桃花坞 第六季',
    'six': '五十公里桃花坞6 第3期',
  };
  @override
  String get id => 'fixture';
  @override
  Future<List<SearchResource>> search(SearchQuery q, {Cancellation? cancellation}) async => [
        for (final e in labels.entries)
          if ((e.key == 'six') == (q.keyword == '五十公里桃花坞6'))
          SearchResource(title: e.value,
              shareUrl: Uri.parse('https://pan.quark.cn/s/${e.key}'), providerId: id)
      ];
}

class Api extends base.Api {
  @override
  Future<SerialDirectoryListing> listSerialDirectory(
          ShareCandidate share, String parent, String path, Cancellation t,
          {int maxPages = 4}) async =>
      SerialDirectoryListing([
        ShareFile(share: share, id: 'e3${share.shareId}', parentId: parent,
            name: '第3期.mp4', size: 3000000000 + share.shareId.length * 1000000, duration: 6000 + share.shareId.length * 7,
            path: '$path/第3期.mp4'),
      ]);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('a Douban season title keeps only that season\'s shares', () async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance(), memory = f.Memory(), api = Api();
    await memory.write('${QuarkWorkspace.registryKey}:fixture-account', {'rootFid': 'root', 'jobs': {}});
    final controller = base.Controller(prefs, MovieWatchStateStore(prefs), api, memory, source: Shares());
    final smart = SmartPreparationService(controller, show, EpisodeBindingStore(prefs));
    smart.attachView(Object());
    expect(smart.titleSeason, 6);
    await smart.discover();
    final shares = {
      for (final c in smart.choices.values)
        for (final k in [c.selected, ...c.backups]) smart.files[k.file]!.share.shareId
    };
    expect(shares, isNot(contains('s5')));
    expect(shares, containsAll(['sixcn', 'six']));
  });

  test('a movie sequel number is not a season', () async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance(), memory = f.Memory();
    final controller = base.Controller(prefs, MovieWatchStateStore(prefs), Api(), memory, source: Shares());
    const movie = ContentItem(id: 'm', title: '流浪地球2', date: '2023', overview: '', isTv: false);
    final smart = SmartPreparationService(controller, movie, EpisodeBindingStore(prefs));
    expect(smart.titleSeason, isNull);
    expect(smart.seasonBaseTitle, isNull);
  });
}
