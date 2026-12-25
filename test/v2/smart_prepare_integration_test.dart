import 'package:flauncher/playback/smart_preparation.dart';
import 'dart:convert';
import 'dart:typed_data';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:flauncher/models/content_item.dart';
import 'package:flauncher/playback/playback_controller.dart';
import 'package:flauncher/playback/movie_watch_state.dart';
import 'package:flauncher/playback/smart_preparation_service.dart';
import 'package:flauncher/playback/episode_binding.dart';
import 'package:flauncher/playback/quark_workspace.dart';
import 'package:flauncher/playback/quark_resolver.dart';
import 'package:flauncher/playback/media_readiness.dart';
import 'package:flauncher/playback/local_range_proxy.dart';
import 'package:flauncher/playback/resource.dart';
import 'package:flauncher/playback/pansou.dart';
import 'package:flauncher/playback/search_provider.dart';
import 'package:flauncher/playback/discovery_storage.dart';
import 'final_resolver_test.dart' as f;

const work = ContentItem(
    id: 'fixture-show', title: '嫁金钗', date: '2026', overview: '', isTv: true);
const share =
    ShareCandidate(shareId: 'fixture-share', name: '嫁金钗 2026 4K DV 高码');

class Source implements SearchProvider {
  bool fail = false;
  @override
  String get id => 'fixture';
  @override
  Future<List<SearchResource>> search(SearchQuery q,
      {Cancellation? cancellation}) async {
    if (fail) throw const PlaybackFailure('RATE_LIMITED');
    return [
      SearchResource(
          title: share.name,
          shareUrl: Uri.parse('https://pan.quark.cn/s/${share.shareId}'),
          providerId: id)
    ];
  }
}

class Api extends QuarkShareResolver {
  final owned = <String, List<ShareFile>>{};
  final taskRows = <String, Map<String, dynamic>>{};
  int saves = 0, creates = 0, lastEpisode = 22;
  int sizeOf(String source) => 6000000000;
  bool partial = false, failListing = false;
  String account = 'fixture-account';
  Api() {
    owned['0'] = [row('root', '0', 'YUANYING', dir: true)];
    owned['root'] = [];
  }
  static ShareFile row(String id, String parent, String name,
          {bool dir = false, int size = 6000000000}) =>
      ShareFile(
          share: const ShareCandidate(shareId: 'owned', name: 'fixture'),
          id: id,
          parentId: parent,
          name: name,
          size: dir ? 0 : size,
          directory: dir,
          accountOwned: true);
  @override
  Future<String?> workspaceAccount() async => account;
  @override
  Future<SerialDirectoryListing> listSerialDirectory(
      ShareCandidate share, String parent, String path, Cancellation t,
      {int maxPages = 4}) async {
    if (failListing) throw const PlaybackFailure('NETWORK_TIMEOUT');
    return SerialDirectoryListing([
      for (var i = 19; i <= lastEpisode; i++)
        ShareFile(
            share: share,
            id: 'episode$i',
            parentId: parent,
            name: 'S01E$i.mkv',
            size: 6000000000,
            duration: 3000,
            path: '$path/S01E$i.mkv')
    ], complete: !partial);
  }

  @override
  Future<Map<String, dynamic>> archiveShareAccess(
          ShareFile file, Cancellation t) async =>
      {'fileToken': 'fixture', 'stoken': 'fixture'};
  @override
  Future<Map<String, dynamic>> archiveSubmission(
          String path, Cancellation t, Map<String, dynamic> body) =>
      archiveApi(path, t, body: body);
  @override
  Future<Map<String, dynamic>> archiveApi(String path, Cancellation t,
      {Map<String, dynamic>? body,
      Map<String, String> params = const {}}) async {
    t.check();
    if (path == 'file/sort')
      return {
        'data': {
          'list': [
            for (final r in owned[params['pdir_fid']] ?? [])
              {
                'fid': r.id,
                'pdir_fid': r.parentId,
                'file_name': r.name,
                'dir': r.directory
              }
          ]
        }
      };
    if (path == 'file') {
      final parts = (body!['dir_path'] as String)
          .split('/')
          .where((s) => s.isNotEmpty)
          .toList();
      final parent = parts.length == 2 ? 'root' : owned['root']!.single.id,
          name = parts.last,
          id = 'created${creates++}';
      owned.putIfAbsent(parent, () => []).add(row(id, parent, name, dir: true));
      owned[id] = [];
      return {
        'data': {'fid': id, 'pdir_fid': parent}
      };
    }
    if (path == 'share/sharepage/save') {
      final parent = body!['to_pdir_fid'] as String,
          source = (body['fid_list'] as List).single as String;
      final id = 'saved${saves++}', task = 'save$saves';
      owned[parent]!.add(row(
          id,
          parent,
          source == 'movie'
              ? '嫁金钗.2026.4K.DV.mkv'
              : 'S01E${source.substring(7)}.mkv', size: sizeOf(source)));
      taskRows[task] = {
        'task_id': task,
        'status': 2,
        'save_as': {
          'to_pdir_fid': parent,
          'save_as_top_fids': [id]
        }
      };
      return {
        'data': {'task_id': task}
      };
    }
    if (path == 'task') return {'data': taskRows[params['task_id']]};
    throw StateError('Unexpected cloud API $path');
  }

  @override
  Future<List<ShareFile>> listOwned(ShareFile c, Cancellation t) async {
    t.check();
    return owned[c.parentId] ?? [];
  }

  @override
  Future<ResolvedMedia> resolveShare(
          ShareFile file, Cancellation token) async =>
      ResolvedMedia(
          file: file,
          upstream: Uri.parse('https://fixture.invalid/media'),
          headers: {},
          refresh: (_) => throw StateError('Unexpected refresh'));
}

class NumericZipApi extends Api {
  bool wrongSeason = false;
  @override
  Future<SerialDirectoryListing> listSerialDirectory(
          ShareCandidate share, String parent, String path, Cancellation token,
          {int maxPages = 4}) async =>
      SerialDirectoryListing([
        for (var i = 19; i <= 22; i++)
          ShareFile(
              share: share,
              id: 'zip$i',
              parentId: parent,
              name: '$i.zip',
              size: 6000000000,
              path: '$path/${wrongSeason ? 'S02/' : ''}$i.zip')
      ]);
}

class MovieApi extends Api {
  @override
  Future<SerialDirectoryListing> listSerialDirectory(
          ShareCandidate share, String parent, String path, Cancellation token,
          {int maxPages = 4}) async =>
      SerialDirectoryListing([
        ShareFile(
            share: share,
            id: 'movie',
            parentId: parent,
            name: '嫁金钗.2026.4K.DV.mkv',
            size: 6000000000,
            duration: 6000,
            path: '$path/嫁金钗.2026.4K.DV.mkv')
      ]);
}

class Ready extends MediaReadiness {
  @override
  Future<void> verify(ResolvedMedia media, Cancellation token) async {
    token.check();
    media.verifiedPrefix = Uint8List(4096);
  }
}

class Controller extends PlaybackController {
  final Api api;
  final ResourceDiscoveryStorage memory;
  final Ready ready = Ready();
  @override
  QuarkShareResolver get quark => api;
  @override
  ResourceDiscoveryStorage get discoveryStorage => memory;
  @override
  MediaReadiness get mediaReadiness => ready;
  Controller(super.preferences, super.watch, this.api, this.memory,
      {SearchProvider? source})
      : super(searchProvider: source ?? Source());
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test(
      'numeric ZIP directory has equal episode evidence and wrong seasons remain rejected',
      () async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance(),
        memory = f.Memory(),
        api = NumericZipApi(),
        owner = Controller(prefs, MovieWatchStateStore(prefs), api, memory);
    final service =
        SmartPreparationService(owner, work, EpisodeBindingStore(prefs));
    await service.discover();
    expect(service.choices.keys.toSet(), {'1:19', '1:20', '1:21', '1:22'});
    expect(service.choices.values.every((c) => c.selected.zip), true);
    expect(api.saves, 0);
    api.wrongSeason = true;
    await service.discover();
    expect(service.choices, isEmpty);
    expect(api.saves, 0);
    owner.dispose();
  });
  test('a TMDB whole-series entry keeps later seasons; a picked season narrows it',
      () async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance(),
        memory = f.Memory(),
        api = NumericZipApi()..wrongSeason = true,
        owner = Controller(prefs, MovieWatchStateStore(prefs), api, memory);
    const series = ContentItem(
        id: 'fixture-show', title: '嫁金钗', date: '2026', overview: '', isTv: true,
        popularity: {'tmdbSeasons': '3'});
    final service =
        SmartPreparationService(owner, series, EpisodeBindingStore(prefs));
    await service.discover();
    expect(service.choices.keys.toSet(), {'2:19', '2:20', '2:21', '2:22'});
    service.focusSeason = 1;
    await service.discover();
    expect(service.choices, isEmpty);
    expect(api.saves, 0);
    owner.dispose();
  });
  test(
      'movie uses the same owned save-only readiness flow without a fake episode slot',
      () async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance(),
        memory = f.Memory(),
        api = MovieApi();
    await memory.write('${QuarkWorkspace.registryKey}:fixture-account',
        {'rootFid': 'root', 'jobs': {}});
    final owner = Controller(prefs, MovieWatchStateStore(prefs), api, memory);
    const film = ContentItem(
        id: 'fixture-film',
        title: '嫁金钗',
        date: '2026',
        overview: '',
        isTv: false);
    final smart =
        SmartPreparationService(owner, film, EpisodeBindingStore(prefs));
    await smart.discover();
    expect(api.saves, 0);
    expect(smart.choices.keys, ['movie']);
    await smart.prepare(slot: 'movie');
    expect(api.saves, 1);
    expect(smart.sampleReady, true);
    expect(smart.plan!.target, 'movie');
    expect(smart.plan!.media.keys, ['movie']);
    owner.dispose();
  });
  test(
      'movie rejects episode candidates and manual backup choice survives restart',
      () async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance(),
        memory = f.Memory(),
        api = Api();
    await memory.write('${QuarkWorkspace.registryKey}:fixture-account',
        {'rootFid': 'root', 'jobs': {}});
    final owner = Controller(prefs, MovieWatchStateStore(prefs), api, memory),
        store = EpisodeBindingStore(prefs);
    final film = SmartPreparationService(
        owner,
        const ContentItem(
            id: 'film-reject',
            title: '嫁金钗',
            date: '2026',
            overview: '',
            isTv: false),
        store);
    await film.discover();
    expect(film.choices, isEmpty);
    expect(api.saves, 0);
    final smart = SmartPreparationService(owner, work, store);
    await smart.prepare(slot: '1:19');
    final first = smart.choices['1:19']!,
        original = smart.files[first.selected.file]!;
    final alternate = ShareFile(
        share: const ShareCandidate(
            shareId: 'backup-share', name: '嫁金钗 2026 4K DV 高码'),
        id: original.id,
        parentId: original.parentId,
        name: original.name,
        size: original.size,
        duration: original.duration,
        path: original.path);
    smart.files[alternate.identity.id] = alternate;
    final backup = SmartCandidate(
        source: 'backup-share:0',
        file: alternate.identity.id,
        slot: '1:19',
        label: '4K DV 高码',
        bytes: alternate.size,
        state: EvidenceState.verified);
    smart.choices['1:19'] =
        SmartChoice(first.selected, [backup], false, 'fixture backup');
    await smart.useBackup();
    expect(smart.choices['1:19']!.selected.file, backup.file);
    expect(smart.plan!.watch.confirmed, false);
    final restored = SmartPreparationService(owner, work, store);
    await restored.restore();
    expect(restored.choices['1:19']!.selected.file, backup.file);
    expect(restored.plan!.excludedSources, contains(first.selected.source));
    api.account = 'another-account';
    await restored.restore();
    expect(restored.sampleReady, false);
    expect(restored.selectedMedia, isEmpty);
    api.account = 'fixture-account';
    await restored.restore();
    expect(restored.sampleReady, true);
    expect(restored.choices['1:19']!.selected.file, backup.file);
    expect(api.saves, 2);
    owner.dispose();
  });
  test(
      'actual save-only queue prepares next-to-watch, publishes stable slots, 300s unlocks more than3, restart reuses media',
      () async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance(),
        memory = f.Memory(),
        api = Api();
    await memory.write('${QuarkWorkspace.registryKey}:fixture-account',
        {'rootFid': 'root', 'jobs': {}});
    final owner = Controller(prefs, MovieWatchStateStore(prefs), api, memory);
    final store = EpisodeBindingStore(prefs),
        smart = SmartPreparationService(owner, work, store);
    owner.smartPreparations['default:${work.key}'] = smart;
    await smart.prepare(slot: '1:19');
    expect(api.saves, 1);
    expect(smart.sampleReady, true);
    expect(smart.progress, 100);
    final binding = store.load(work.key).single;
    expect(EpisodeProjection.fromBinding(binding).units.single.locator.episodes,
        [19]);
    await smart.onWatch('first', 1, 299999);
    expect(api.saves, 1);
    await smart.onWatch('first', 1, 300000);
    for (var i = 0; i < 200 && smart.selectedMedia.length < 4; i++)
      await Future<void>.delayed(const Duration(milliseconds: 5));
    await smart.batch?.completion;
    expect(api.saves, 4);
    expect(smart.selectedMedia.length, 4);
    expect(api.creates, 5); // one work + four receipt scopes
    final restored = SmartPreparationService(owner, work, store);
    await restored.restore();
    await restored.batch?.completion;
    expect(api.saves, 4);
    expect(restored.plan!.watch.confirmed, true);
    api.lastEpisode = 24;
    await smart.discover();
    for (var i = 0; i < 200 && smart.selectedMedia.length < 6; i++)
      await Future<void>.delayed(const Duration(milliseconds: 5));
    await smart.batch?.completion;
    expect(api.saves, 6);
    expect(smart.selectedMedia.length, 6);
    await smart.discover();
    await smart.batch?.completion;
    expect(api.saves, 6);
    api.failListing = true;
    (owner.searchProvider as Source).fail = true;
    await smart.discover();
    expect(smart.discoveryComplete, false);
    expect(smart.selectedMedia.length, 6);
    expect(api.saves, 6);
    (owner.searchProvider as Source).fail = false;
    api.failListing = false;
    final noIntent = SmartPreparationService(
        owner,
        const ContentItem(
            id: 'other', title: '嫁金钗', date: '2026', overview: '', isTv: true),
        store);
    await noIntent.discover();
    expect(noIntent.plan, isNull);
    expect(api.saves, 6);

    expect(jsonDecode(prefs.getString('smart.prepare.index')!) is Map, true);
    owner.dispose();
  });
}
