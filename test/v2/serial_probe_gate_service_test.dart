import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:flauncher/models/content_item.dart';
import 'package:flauncher/playback/smart_preparation_service.dart';
import 'package:flauncher/playback/episode_binding.dart';
import 'package:flauncher/playback/movie_watch_state.dart';
import 'package:flauncher/playback/resource.dart';
import 'package:flauncher/playback/pansou.dart';
import 'package:flauncher/playback/search_provider.dart';
import 'smart_prepare_integration_test.dart' as base;
import 'final_resolver_test.dart' as f;

const show = ShareCandidate(shareId: 'gate-show-share', name: '门禁测试剧 4K DV 高码');

class Api extends base.Api {
  int reads = 0;
  @override
  Future<SerialDirectoryListing> listSerialDirectory(
      ShareCandidate s, String parent, String path, Cancellation t,
      {int maxPages = 4}) async {
    t.check();
    reads++;
    return SerialDirectoryListing([
      for (var i = 1; i <= 3; i++)
        ShareFile(share: s, id: 'ep$i', parentId: parent,
            name: '门禁测试剧.S01E0$i.2160p.DV.高码.mkv', path: '$path/门禁测试剧.S01E0$i.2160p.DV.高码.mkv',
            size: 6000000000, duration: 2700, videoWidth: 3840)
    ]);
  }
}

class Source implements SearchProvider {
  int calls = 0;
  @override
  String get id => 'fixture';
  @override
  Future<List<SearchResource>> search(SearchQuery q, {Cancellation? cancellation}) async {
    calls++;
    return [SearchResource(title: show.name, shareUrl: Uri.parse('https://pan.quark.cn/s/${show.shareId}'), providerId: id)];
  }
}

ContentItem item({Map<String, String> popularity = const {}}) => ContentItem(
    id: 'douban:900', isTv: true, title: '门禁测试剧', date: '2026', overview: '',
    providerIds: const {'douban': '900'}, popularity: popularity);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  Future<(SmartPreparationService, Source, base.Controller)> discovered(ContentItem content) async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final source = Source();
    final controller = base.Controller(prefs, MovieWatchStateStore(prefs), Api(), f.Memory(), source: source);
    final smart = SmartPreparationService(controller, content, EpisodeBindingStore(prefs));
    final owner = Object();
    smart.attachView(owner);
    await smart.discover(owner: owner);
    smart.detachView(owner);
    return (smart, source, controller);
  }

  test('finished series with 4K high-bitrate episodes is not auto-probed on later entries', () async {
    final (smart, _, controller) = await discovered(item(popularity: {'episodesInfo': '3集全', 'episodesInfoSubject': '900'}));
    expect(smart.choices.keys.toSet(), {'1:1', '1:2', '1:3'});
    smart.checked = DateTime.now().subtract(const Duration(days: 2));
    expect(smart.autoProbeSkip, 'satisfied');
    expect(smart.discoveryDue, isFalse);
    controller.dispose();
  });

  test('page detail metadata enables the gate for a service created from a plain item', () async {
    final (smart, _, controller) = await discovered(item());
    smart.checked = DateTime.now().subtract(const Duration(days: 2));
    expect(smart.autoProbeSkip, isNull);
    expect(smart.discoveryDue, isTrue);
    smart.noteMetadata(item(popularity: {'episodesInfo': '3集全', 'episodesInfoSubject': '900'}));
    expect(smart.discoveryDue, isFalse);
    controller.dispose();
  });

  test('an airing series keeps the existing schedule', () async {
    final (smart, _, controller) = await discovered(item(popularity: {'episodesInfo': '更新至3集', 'episodesInfoSubject': '900'}));
    smart.checked = DateTime.now().subtract(const Duration(days: 2));
    expect(smart.autoProbeSkip, isNull);
    expect(smart.discoveryDue, isTrue);
    controller.dispose();
  });

  test('manual discovery still runs for a gated series', () async {
    final (smart, source, controller) = await discovered(item(popularity: {'episodesInfo': '3集全', 'episodesInfoSubject': '900'}));
    final before = source.calls;
    final owner = Object();
    smart.attachView(owner);
    await smart.discover(owner: owner);
    smart.detachView(owner);
    expect(source.calls, greaterThan(before));
    controller.dispose();
  });
}
