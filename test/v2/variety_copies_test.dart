import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:flauncher/models/content_item.dart';
import 'package:flauncher/playback/episode_binding.dart';
import 'package:flauncher/playback/movie_watch_state.dart';
import 'package:flauncher/playback/pansou.dart';
import 'package:flauncher/playback/quark_workspace.dart';
import 'package:flauncher/playback/resource.dart';
import 'package:flauncher/playback/search_provider.dart';
import 'package:flauncher/playback/smart_preparation_service.dart';
import 'package:flauncher/providers/variety_youtube.dart';
import 'package:flauncher/widgets/variety_catalogue.dart';
import 'smart_prepare_integration_test.dart' as base;
import 'final_resolver_test.dart' as f;

const show = ContentItem(id: 'variety-copies', title: '某综艺 第二季', date: '2026', overview: '', isTv: true, kind: 'variety');

class Shares implements SearchProvider {
  final List<String> ids;
  Shares(this.ids);
  @override
  String get id => 'fixture';
  @override
  Future<List<SearchResource>> search(SearchQuery q, {Cancellation? cancellation}) async => [
        for (final s in ids)
          SearchResource(title: '某综艺 第二季 $s 1080P', shareUrl: Uri.parse('https://pan.quark.cn/s/$s'), providerId: id)
      ];
}

/// Each share holds the files listed for it: name to size.
class Api extends base.Api {
  final Map<String, Map<String, int>> content;
  final gone = <String>{};
  Api(this.content);
  @override
  Future<SerialDirectoryListing> listSerialDirectory(ShareCandidate share, String parent, String path, Cancellation t,
      {int maxPages = 4}) async => SerialDirectoryListing([
        for (final e in content[share.shareId]!.entries)
          ShareFile(share: share, id: '${share.shareId}-${e.key}', parentId: parent, name: e.key, size: e.value,
              duration: 4000, path: '$path/${e.key}', videoWidth: 1920)
      ]);
  /// Saves under the shared file's own size.
  @override
  Future<Map<String, dynamic>> archiveApi(String path, Cancellation t,
      {Map<String, dynamic>? body, Map<String, String> params = const {}}) async {
    if (path != 'share/sharepage/save') return super.archiveApi(path, t, body: body, params: params);
    final id = ((body!['fid_list'] as List).single as String), parent = body['to_pdir_fid'] as String;
    final out = await super.archiveApi(path, t, body: {...body, 'fid_list': ['episode1']});
    final share = content.keys.firstWhere((k) => id.startsWith('$k-')), rows = owned[parent]!;
    final saved = rows.removeLast();
    rows.add(ShareFile(share: saved.share, id: saved.id, parentId: parent, accountOwned: true,
        name: id.substring(share.length + 1), size: content[share]![id.substring(share.length + 1)]!, duration: 4000));
    return out;
  }
  @override
  Future<Map<String, dynamic>> archiveShareAccess(ShareFile file, Cancellation t) async {
    if (gone.contains(file.share.shareId)) throw const PlaybackFailure('SHARE_NOT_FOUND');
    return super.archiveShareAccess(file, t);
  }
}

class NoYoutube extends VarietyYouTube {
  @override
  Future<List<VarietyVideo>> cached(ContentItem _) async => [];
  @override
  Future<List<VarietyVideo>> discover(ContentItem _, {bool force = false}) async => [];
}

const gb = 1 << 30;
Future<(SmartPreparationService, Api, String)> open(Map<String, Map<String, int>> content) async {
  SharedPreferences.setMockInitialValues({});
  final prefs = await SharedPreferences.getInstance(), memory = f.Memory(), api = Api(content);
  await memory.write('${QuarkWorkspace.registryKey}:fixture-account', {'rootFid': 'root', 'jobs': {}});
  final controller = base.Controller(prefs, MovieWatchStateStore(prefs), api, memory, source: Shares(content.keys.toList()));
  final smart = SmartPreparationService(controller, show, EpisodeBindingStore(prefs));
  smart.attachView(Object());
  await smart.discover();
  return (smart, api, smart.choices.keys.firstWhere((k) => k.contains('"1"')));
}

List<String> shares(SmartPreparationService s, String slot) =>
    [s.choices[slot]!.selected, ...s.choices[slot]!.backups].map((c) => s.files[c.file]!.share.shareId).toList();
String playing(SmartPreparationService s, String slot) => s.files[s.plan!.inputs[slot]]!.share.shareId;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const first = '2026.06.27-第1期上.mp4';

  test('files of the season before, mixed into the share, are left out', () async {
    final (smart, _, slot) = await open({
      'mix': {'2025.07.27-第1期上.mp4': 3 * gb, first: gb, '2025.10.01-第13期.mp4': gb},
      'b': {first: gb + 9000000},
    });
    expect([for (final c in smart.choices.values) for (final x in [c.selected, ...c.backups]) smart.files[x.file]!.name],
        everyElement(startsWith('2026')));
    expect(shares(smart, slot).toSet(), {'mix', 'b'});
    expect(smart.choices.keys, hasLength(1));
  });

  test('a wrongly listed year does not empty the list', () async {
    final (smart, _, slot) = await open({'a': {'2025.07.27-第1期上.mp4': gb}});
    expect(shares(smart, slot), ['a']);
  });

  test('a share that is gone leaves the front; a copy saved from it stays usable', () async {
    final (smart, api, slot) = await open({'a': {first: 3 * gb}, 'b': {first: 2 * gb}, 'c': {first: gb}});
    final top = shares(smart, slot).first;
    api.gone.add(top);
    await smart.prepare(slot: slot);
    expect(playing(smart, slot), isNot(top));
    expect(shares(smart, slot), isNot(contains(top)));
    // The share of the saved copy goes too: the saved file is still the source.
    final kept = playing(smart, slot);
    await smart.noteGoneShare(kept);
    expect(shares(smart, slot), contains(kept));
    expect(smart.selectedMedia.containsKey(slot), isTrue);
    // A new search listing it again does not bring the dead one back.
    await smart.discover();
    expect(shares(smart, slot), isNot(contains(top)));
  });

  test('a copy picked by hand replaces the prepared one, and stays', () async {
    final (smart, api, slot) = await open({'a': {first: 3 * gb}, 'b': {first: 2 * gb}, 'c': {first: gb}});
    await smart.prepare(slot: slot);
    final original = smart.plan!.inputs[slot], other = smart.choices[slot]!.backups.last;
    expect(await smart.useVarietyCopy(slot, other.file), isTrue);
    expect(smart.plan!.inputs[slot], other.file);
    expect(smart.choices[slot]!.selected.file, other.file);
    await smart.discover();
    await smart.prepare(slot: slot);
    expect(smart.plan!.inputs[slot], other.file);
    // One that cannot be prepared changes nothing.
    final dead = smart.choices[slot]!.backups.firstWhere((c) => c.file != original);
    api.gone.add(smart.files[dead.file]!.share.shareId);
    expect(await smart.useVarietyCopy(slot, dead.file), isFalse);
    expect(smart.plan!.inputs[slot], other.file);
    expect(smart.selectedMedia.containsKey(slot), isTrue);
    expect(smart.plan!.manualChoices[slot], other.file);
    expect(smart.error, contains('仍保留'));
  });

  test('a broken copy moves on, skipping copies of the same size', () async {
    final (smart, _, slot) = await open({'a': {first: 3 * gb}, 'same': {first: 3 * gb + 16}, 'c': {first: gb}});
    final file = [smart.choices[slot]!.selected, ...smart.choices[slot]!.backups]
        .firstWhere((c) => smart.files[c.file]!.share.shareId == 'a').file;
    expect(await smart.useVarietyCopy(slot, file), isTrue);
    final next = await smart.replaceBrokenVariety(slot);
    expect(next, isNotNull);
    expect(playing(smart, slot), 'c');
    expect(shares(smart, slot), ['c']);
    // The last copy is broken as well: nothing left, and it is still there to retry.
    expect(await smart.replaceBrokenVariety(slot), isNull);
    expect(playing(smart, slot), 'c');
  });

  testWidgets('a broken file is replaced while playing; the page lists the copies', (tester) async {
    late SmartPreparationService smart;
    late String slot;
    await tester.runAsync(() async {
      final (s, _, k) = await open({'a': {first: 3 * gb}, 'b': {first: gb}});
      smart = s; slot = k;
    });
    final played = <String>[];
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: VarietyCatalogue(owner: smart, youtubeFactory: () => NoYoutube(),
        play: (k) async {
          played.add(playing(smart, k));
          if (played.length == 1) throw const PlaybackFailure('MEDIA_BROKEN');
        }, details: (_) async {}, moreResources: () {}, library: () {}))));
    Future<void> settle() async {
      for (var i = 0; i < 30; i++) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 10)));
        await tester.pump(const Duration(milliseconds: 100));
      }
    }
    await settle();
    await tester.longPress(find.text('第1期上'));
    await settle();
    expect(find.textContaining('夸克主源'), findsOneWidget);
    expect(find.textContaining('夸克备用1'), findsOneWidget);
    expect(find.textContaining('YouTube来源'), findsNothing);
    await tester.tap(find.textContaining('夸克主源'));
    await settle();
    expect(played, hasLength(2));
    expect(played.toSet(), {'a', 'b'});
    expect(playing(smart, slot), played.last);
    expect(smart.service.playerNotice, contains('已换成'));
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(minutes: 10));
  });
}
