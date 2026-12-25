import 'package:flauncher/widgets/tv_tile.dart';
import 'package:flauncher/playback/local_range_proxy.dart';
import 'package:provider/provider.dart';
import 'package:flauncher/providers/personalization.dart';
import 'package:flauncher/playback/playback_controller.dart';
import 'package:flauncher/playback/serial_content_controller.dart';
import 'package:flauncher/playback/media_readiness.dart';
import 'package:flauncher/playback/context_qualification.dart';
import 'package:flauncher/widgets/serial_content_page.dart';
import 'dart:async';
import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:flauncher/models/content_item.dart';
import 'package:flauncher/playback/smart_preparation.dart';
import 'package:flauncher/playback/smart_preparation_service.dart';
import 'package:flauncher/playback/episode_binding.dart';
import 'package:flauncher/playback/movie_watch_state.dart';
import 'package:flauncher/playback/quark_workspace.dart';
import 'package:flauncher/playback/resource.dart';
import 'package:flauncher/playback/pansou.dart';
import 'package:flauncher/playback/search_provider.dart';
import 'package:flauncher/widgets/smart_start_dialog.dart';
import 'smart_prepare_integration_test.dart' as f;
import 'final_resolver_test.dart' as r;

class DualSource extends f.Source {
  @override
  Future<List<SearchResource>> search(SearchQuery q,
          {Cancellation? cancellation}) async =>
      [
        for (final id in ['fixture-share', 'other-share'])
          SearchResource(
              title: f.share.name,
              shareUrl: Uri.parse('https://pan.quark.cn/s/$id'),
              providerId: this.id)
      ];
}

class UpdateApi extends f.Api {
  bool updated = false, variety = false;
  @override
  Future<SerialDirectoryListing> listSerialDirectory(
          ShareCandidate s, String parent, String path, Cancellation t,
          {int maxPages = 4}) async =>
      SerialDirectoryListing([
        for (final i in s.shareId == 'other-share'
            ? (updated ? [20] : <int>[])
            : (updated ? [18, 19] : [18]))
          ShareFile(
              share: s,
              id: 'episode$i',
              parentId: parent,
              name: variety ? '第${i}期.mkv' : 'S01E$i.mkv',
              size: 6000000000,
              duration: 3000,
              path: '$path/${variety ? '第${i}期' : 'S01E$i'}.mkv')
      ]);
}

class VarietyApi extends f.Api {
  final names = ['2026-11-01 上.mkv', '2026-11-01 下.mkv', '2026-11-02 上.mkv'];
  @override
  Future<SerialDirectoryListing> listSerialDirectory(
          ShareCandidate s, String parent, String path, Cancellation t,
          {int maxPages = 4}) async =>
      SerialDirectoryListing([
        for (var i = 0; i < names.length; i++)
          ShareFile(
              share: s,
              id: 'episode$i',
              parentId: parent,
              name: names[i],
              size: 6000000000,
              duration: 3000,
              path: '$path/${names[i]}')
      ]);
  @override
  Future<Map<String, dynamic>> archiveApi(String path, Cancellation t,
      {Map<String, dynamic>? body,
      Map<String, String> params = const {}}) async {
    final response =
        await super.archiveApi(path, t, body: body, params: params);
    if (path == 'share/sharepage/save') {
      final parent = body!['to_pdir_fid'] as String,
          index = int.parse(
              (body['fid_list'] as List).single.toString().substring(7));
      final previous = owned[parent]!.removeLast();
      owned[parent]!.add(f.Api.row(previous.id, parent, names[index]));
    }
    return response;
  }
}

class HeldReady extends MediaReadiness {
  final started = Completer<void>(), released = Completer<void>();
  bool first = true;
  @override
  Future<void> verify(ResolvedMedia media, Cancellation t) async {
    if (first) {
      first = false;
      started.complete();
      await released.future;
    }
    // Deliberately late external completion: the service must reject its old revision.
    media.verifiedPrefix = Uint8List(4096);
  }
}

class HeldController extends f.Controller {
  final held = HeldReady();
  HeldController(p, w, a, m) : super(p, w, a, m);
  @override
  MediaReadiness get mediaReadiness => held;
}

/// Every episode here is a zip: nothing plays from the share before it is saved.
class ZipSmart extends SmartPreparationService {
  ZipSmart(super.service, super.target, super.store);
  @override
  bool waitsForArchive(String slot) => !selectedMedia.containsKey(slot);
  @override
  ShareFile? directPlayable(String slot) => null;
}

Future<(f.Controller, SmartPreparationService)> setup(f.Api api,
    {bool variety = false, SearchProvider? source}) async {
  SharedPreferences.setMockInitialValues({});
  final prefs = await SharedPreferences.getInstance(), memory = r.Memory();
  await memory.write('${QuarkWorkspace.registryKey}:fixture-account',
      {'rootFid': 'root', 'jobs': {}});
  final owner = f.Controller(prefs, MovieWatchStateStore(prefs), api, memory,
      source: source);
  final work = variety
      ? const ContentItem(
          id: 'variety',
          title: '嫁金钗',
          date: '2026',
          overview: '',
          isTv: true,
          kind: 'variety')
      : f.work;
  return (
    owner,
    SmartPreparationService(owner, work, EpisodeBindingStore(prefs))
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test(
      'canonical defaults never silently substitute a missing resume; natural issue order',
      () {
    expect(SmartSlots.initial(['1:10', '1:2']), '1:2');
    expect(SmartSlots.initial(['1:2'], resume: '1:8', saved: '1:2'), '1:8');
    expect(SmartSlots.initial(['1:2'], saved: '1:2'), '1:2');
    final issues = [
      jsonEncode(['variety', null, '10', null, null]),
      jsonEncode(['variety', null, '2', null, null])
    ];
    expect(SmartSlots.ordered(issues).first, issues.last);
  });
  testWidgets(
      'start picker defaults, remote activation, explicit change, missing and back',
      (tester) async {
    String? result;
    await tester.pumpWidget(MaterialApp(
        home: Builder(
            builder: (ctx) => TextButton(
                onPressed: () async {
                  result = await showSmartStartDialog(ctx, ['1:2', '1:3'],
                      initial: '1:3', variety: false);
                },
                child: const Text('open')))));
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    expect(find.text('第1季 第3集（默认）'), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(result, '1:3');
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('第1季 第2集'));
    await tester.pumpAndSettle();
    expect(result, '1:2');
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(result, isNull);
  });
  testWidgets(
      'unavailable resume offers discovery, variety displays date and segment',
      (tester) async {
    String? result;
    final key = jsonEncode(['variety', '2026-11-01', null, '上', null]);
    await tester.pumpWidget(MaterialApp(
        home: Builder(
            builder: (ctx) => TextButton(
                onPressed: () async {
                  result = await showSmartStartDialog(ctx, [key],
                      initial: jsonEncode(
                          ['variety', '2026-11-02', null, '上', null]),
                      variety: true);
                },
                child: const Text('open')))));
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    expect(find.textContaining('暂未找到可靠资源'), findsOneWidget);
    expect(find.text('2026-11-01 · 上'), findsOneWidget);
    await tester.tap(find.text('继续探查资源'));
    await tester.pumpAndSettle();
    expect(result, 'discover');
  });
  test(
      'chosen start persists; missing target writes nothing; confirmed queue starts after selected item',
      () async {
    final api = f.Api();
    final (owner, smart) = await setup(api);
    await smart.discover();
    expect(api.saves, 0);
    await smart.prepare(slot: '1:30');
    expect(smart.plan, isNull);
    expect(api.saves, 0);
    await smart.prepare(slot: '1:21');
    expect(smart.plan!.target, '1:21');
    expect(smart.progress, 100);
    final restored = SmartPreparationService(owner, f.work, smart.store);
    await restored.restore();
    expect(restored.plan!.target, '1:21');
    expect(restored.sampleReady, true);
    expect(api.saves, 1);
    await smart.onWatch('s', smart.plan!.revision, 300000);
    await smart.batch?.completion;
    for (var i = 0; i < 100 && smart.selectedMedia.length < 4; i++)
      await Future<void>.delayed(const Duration(milliseconds: 5));
    await smart.batch?.completion;
    expect(smart.selectedMedia.keys.toList(), ['1:21', '1:22', '1:19', '1:20']);
    owner.dispose();
  });
  for (final variety in [false, true])
    test('partial known update still discovers other source: variety=$variety',
        () async {
      final api = UpdateApi()..variety = variety;
      final (owner, smart) =
          await setup(api, variety: variety, source: DualSource());
      await smart.discover();
      expect(smart.choices.length, 1);
      expect(smart.choices.values.single.awaitingUpgrade, false);
      api.updated = true;
      await smart.discover();
      expect(smart.choices.length, 3);
      expect(
          smart.choices.values
              .any((c) => c.selected.source.startsWith('other-share:')),
          true);
      expect(api.saves, 0);
      owner.dispose();
    });
  test(
      'variety date and part survive save readiness and restart without automatic season preparation',
      () async {
    final api = VarietyApi();
    final (owner, smart) = await setup(api, variety: true);
    await smart.discover();
    expect(smart.choices.length, 3);
    final keys = SmartSlots.ordered(smart.choices.keys);
    expect(SmartSlots.label(keys[1]), '2026-11-01 · 下');
    await smart.prepare(slot: keys[1]);
    expect(smart.sampleReady, true);
    expect(api.saves, 1);
    final restored = SmartPreparationService(owner, smart.target, smart.store);
    await restored.restore();
    expect(restored.plan!.target, keys[1]);
    expect(restored.sampleReady, true);
    await smart.onWatch('variety', smart.plan!.revision, 299999);
    expect(api.saves, 1);
    await smart.onWatch('variety', smart.plan!.revision, 300000);
    await Future<void>.delayed(const Duration(milliseconds:20));
    await smart.batch?.completion;
    // Revised product rule: a variety programme never queues other issues.
    expect(smart.selectedMedia.keys.toList(), [keys[1]]);expect(api.saves,1);
    await smart.prepare(slot:keys[2]);expect(api.saves,2);
    expect(smart.selectedMedia.keys.toList(),[keys[1],keys[2]]);
    owner.dispose();
  });
  test(
      'manual backup increments once and stale watch cannot confirm new revision',
      () async {
    final api = f.Api();
    final (owner, smart) = await setup(api);
    await smart.prepare(slot: '1:19');
    final p = smart.plan!, before = p.revision;
    final old = smart.choices['1:19']!,
        original = smart.files[old.selected.file]!;
    final file = ShareFile(
        share:
            const ShareCandidate(shareId: 'backup', name: '嫁金钗 2026 4K DV 高码'),
        id: original.id,
        parentId: original.parentId,
        name: original.name,
        size: original.size,
        path: original.path);
    smart.files[file.identity.id] = file;
    final backup = SmartCandidate(
        source: 'backup:0',
        file: file.identity.id,
        slot: '1:19',
        label: '4K DV 高码',
        bytes: file.size,
        state: EvidenceState.verified);
    smart.choices['1:19'] =
        SmartChoice(old.selected, [backup], false, 'fixture');
    await smart.useBackup();
    expect(p.revision, before + 1);
    expect(api.saves, 2);
    await smart.onWatch('stale', before, 300000);
    expect(p.watch.confirmed, false);
    expect(p.media.length, 1);
    expect(smart.sampleReady, true);
    owner.dispose();
  });
  testWidgets(
      'actual TV and variety detail prepare buttons ask before any cloud save',
      (tester) async {
    tester.view.physicalSize = const Size(1920, 1080);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.runAsync(ContextQualifier.load);
    for (final variety in [false, true]) {
      final (owner, smart) =
          await setup(variety ? VarietyApi() : f.Api(), variety: variety);
      final people = Personalization(owner.preferences);
      final primary = FocusNode();
      owner.smartPreparations['default:${smart.target.key}'] = smart;
      final model = SerialContentController(smart.target, smart.store,
          search: (_, __) async => [],
          read: (_, __, ___, ____) async => const SerialDirectoryListing([]));
      await tester.pumpWidget(MultiProvider(
          providers: [
            ChangeNotifierProvider.value(value: people),
            ChangeNotifierProvider.value(value: owner.watch),
            ChangeNotifierProvider<PlaybackController>.value(value: owner)
          ],
          child: MaterialApp(
              home: Scaffold(
                  body: SerialContentPage(
                      content: smart.target,
                      controller: model,
                      startController: false,
                      detailPresentation: true,
                      primaryFocus: primary,
                      embedded: true,
                      playFile: (_) async {})))));
      await tester.pumpAndSettle();
      expect(owner.api.saves, 0);
      final nodes=tester.widgetList<TvTile>(find.byType(TvTile)).map((t)=>t.focusNode).whereType<FocusNode>().toList();
      expect(nodes.toSet().length,nodes.length);
      // The page's first focus on the button row moves once to the entry programme.
      primary.requestFocus();await tester.pumpAndSettle();
      primary.requestFocus();await tester.pumpAndSettle();
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);await tester.pumpAndSettle();
      expect(FocusManager.instance.primaryFocus?.debugLabel,'Serial more');
      smart.notifyListeners();await tester.pumpAndSettle();
      expect(FocusManager.instance.primaryFocus?.debugLabel,'Serial more');
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);await tester.pumpAndSettle();
      expect(primary.hasFocus,true);
      if(variety){
        expect(find.text('刷新节目目录'),findsOneWidget);expect(smart.choices.length,3);expect(owner.api.saves,0);
        final toggle=find.textContaining('花絮等');expect(toggle,findsOneWidget);
        await tester.tap(toggle);await tester.pumpAndSettle();
        expect(owner.preferences.getBool('variety.catalogue.more.v1:${smart.store.profile}:${smart.target.key}'),true);
        await tester.pumpWidget(const SizedBox());model.dispose();owner.dispose();people.dispose();primary.dispose();continue;
      }
      await tester.tap(find.text('准备观看'));
      await tester.pumpAndSettle();
      expect(find.text(variety?'先选起始期数 / 日期':'先选起始集数'),findsOneWidget);
      expect(smart.choices,isEmpty,reason:'User must choose intent before discovery starts');
      expect(owner.api.saves, 0);
      await tester.tap(find.text(variety?'先查看可用期数':'先查看可用集数'));await tester.pumpAndSettle();
      expect(find.text(variety ? '选择开始观看的期数 / 日期' : '选择开始观看的集数'),findsOneWidget);
      final keys = SmartSlots.ordered(smart.choices.keys);
      final chosen = keys[1];
      await tester.tap(find.text(SmartSlots.label(chosen)));
      await tester.pumpAndSettle();
      expect(smart.plan!.target, chosen);
      expect(smart.progress, 100);
      expect(primary.hasFocus,true);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.select);await tester.pump(const Duration(milliseconds:600));
      await tester.sendKeyUpEvent(LogicalKeyboardKey.select);await tester.pumpAndSettle();
      expect(find.textContaining('资源详情 ·'),findsOneWidget);expect(find.textContaining('不是码流验证'),findsWidgets);
      await tester.tap(find.text('返回'));await tester.pumpAndSettle();expect(primary.hasFocus,true);
      expect(owner.api.saves, 1);
      await tester.pumpWidget(const SizedBox());
      model.dispose();
      owner.dispose();
      people.dispose();
      primary.dispose();
    }
  });
  test('an episode seen to its end prepares what follows, however fast it was watched', () async {
    for (final (completed, stopped) in [(true, false), (false, false), (true, true)]) {
      final api = f.Api();
      final (owner, smart) = await setup(api);
      await smart.discover();
      final first = SmartSlots.ordered(smart.choices.keys).first;
      await smart.prepare(slot: first);
      expect(api.saves, 1);
      if (stopped) smart.cancelFuture();
      final revision = smart.plan!.revision;
      await smart.onWatch('watch', revision, 60000);
      await smart.playbackReturned(smart.selectedMedia[first]!.identity.id, revision, completed);
      await smart.afterPlayback(revision);
      for (var i = 0; i < 100 && smart.selectedMedia.length < smart.choices.length; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      expect(smart.selectedMedia.length, completed && !stopped ? smart.choices.length : 1);
      owner.dispose();
    }
  });
  test('a variety programme seen to its end prepares only the next one, however fast', () async {
    for (final completed in [true, false]) {
      final api = VarietyApi();
      final (owner, smart) = await setup(api, variety: true);
      await smart.discover();
      final first = SmartSlots.ordered(smart.choices.keys).firstWhere((k) => smart.varietyNextSlot(k) != null);
      final next = smart.varietyNextSlot(first)!;
      await smart.prepare(slot: first);
      final revision = smart.plan!.revision;
      final file = smart.selectedMedia[first]!.identity.id;
      await smart.onWatch('watch', revision, 60000, file: file);
      await smart.playbackReturned(file, revision, completed);
      await smart.afterPlayback(revision);
      for (var i = 0; i < 40; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      expect(smart.selectedMedia.keys.toSet(), completed ? {first, next} : {first});
      owner.dispose();
    }
  });
  testWidgets('a chosen zip episode opens by itself once unpacked, not after leaving the page', (tester) async {
    tester.view.physicalSize = const Size(1920, 1080);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.runAsync(ContextQualifier.load);
    for (final leaves in [false, true]) {
      final (owner, plain) = await setup(f.Api());
      final smart = ZipSmart(owner, plain.target, plain.store), people = Personalization(owner.preferences);
      owner.smartPreparations['default:${smart.target.key}'] = smart;
      final model = SerialContentController(smart.target, smart.store,
          search: (_, __) async => [], read: (_, __, ___, ____) async => const SerialDirectoryListing([]));
      final played = <String>[], nav = GlobalKey<NavigatorState>();
      await tester.pumpWidget(MultiProvider(
          providers: [
            ChangeNotifierProvider.value(value: people),
            ChangeNotifierProvider.value(value: owner.watch),
            ChangeNotifierProvider<PlaybackController>.value(value: owner)
          ],
          child: MaterialApp(navigatorKey: nav, home: Scaffold(body: SerialContentPage(
              content: smart.target, controller: model, startController: false,
              detailPresentation: true, embedded: true, playFile: (file) async => played.add(file.name))))));
      await tester.pumpAndSettle();
      await tester.tap(find.text('准备观看'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('先查看可用集数'));
      await tester.pumpAndSettle();
      final chosen = SmartSlots.ordered(smart.choices.keys)[1];
      await tester.tap(find.text(SmartSlots.label(chosen)));
      if (leaves) unawaited(nav.currentState!.push(MaterialPageRoute<void>(builder: (_) => const SizedBox())));
      await tester.pumpAndSettle();
      if (!leaves) expect(smart.selectedMedia.keys, contains(chosen));
      expect(played, leaves ? isEmpty : hasLength(1));
      await tester.pumpWidget(const SizedBox());
      model.dispose();
      owner.dispose();
      plain.dispose();
      people.dispose();
    }
  });
  test(
      'backup waiting for old completion cannot restart after user cancellation',
      () async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance(),
        memory = r.Memory(),
        api = f.Api();
    await memory.write('${QuarkWorkspace.registryKey}:fixture-account',
        {'rootFid': 'root', 'jobs': {}});
    final owner =
        HeldController(prefs, MovieWatchStateStore(prefs), api, memory);
    final smart =
        SmartPreparationService(owner, f.work, EpisodeBindingStore(prefs));
    await smart.discover();
    final old = smart.choices['1:19']!,
        original = smart.files[old.selected.file]!;
    final file = ShareFile(
        share:
            const ShareCandidate(shareId: 'backup', name: '嫁金钗 2026 4K DV 高码'),
        id: original.id,
        parentId: original.parentId,
        name: original.name,
        size: original.size,
        path: original.path);
    smart.files[file.identity.id] = file;
    final backup = SmartCandidate(
        source: 'backup:0',
        file: file.identity.id,
        slot: '1:19',
        label: '4K DV 高码',
        bytes: file.size,
        state: EvidenceState.verified);
    smart.choices['1:19'] =
        SmartChoice(old.selected, [backup], false, 'fixture');
    final preparing = smart.prepare(slot: '1:19');
    await owner.held.started.future;
    final before = smart.plan!.revision, switching = smart.useBackup();
    await Future<void>.delayed(Duration.zero);
    smart.cancelFuture();
    owner.held.released.complete();
    await preparing;
    await switching;
    expect(smart.plan!.revision, before + 2);
    expect(smart.plan!.cancelled, true);
    expect(api.saves, 1);
    expect(smart.sampleReady, false);
    expect(smart.selectedMedia, isEmpty);
    expect(smart.choices['1:19']!.selected.file, backup.file);
    owner.dispose();
  });
  test(
      'movie confirmation never invents remaining episodes, restore and refresh reuse ready media',
      () async {
    final (owner, unused) = await setup(f.MovieApi());
    const movie = ContentItem(
        id: 'movie-coverage',
        title: '嫁金钗',
        date: '2026',
        overview: '',
        isTv: false);
    final smart = SmartPreparationService(owner, movie, unused.store);
    await smart.prepare(slot: 'movie');
    await smart.onWatch('movie', smart.plan!.revision, 300000);
    await smart.batch?.completion;
    expect(smart.plan!.watch.confirmed, true);
    expect(owner.api.saves, 1);
    await smart.discover();
    await smart.batch?.completion;
    expect(smart.choices.keys, ['movie']);
    expect(owner.api.saves, 1);
    final restored = SmartPreparationService(owner, movie, smart.store);
    await restored.restore();
    await restored.batch?.completion;
    expect(restored.sampleReady, true);
    expect(owner.api.saves, 1);
    owner.dispose();
  });
  test(
      'explicit new start supersedes in-flight old target without late publication',
      () async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance(),
        memory = r.Memory(),
        api = f.Api();
    await memory.write('${QuarkWorkspace.registryKey}:fixture-account',
        {'rootFid': 'root', 'jobs': {}});
    final owner =
        HeldController(prefs, MovieWatchStateStore(prefs), api, memory);
    final smart =
        SmartPreparationService(owner, f.work, EpisodeBindingStore(prefs));
    await smart.discover();
    final first = smart.prepare(slot: '1:19');
    await owner.held.started.future;
    final revision = smart.plan!.revision, next = smart.prepare(slot: '1:20');
    owner.held.released.complete();
    await first;
    await next;
    expect(smart.plan!.revision, revision + 1);
    expect(smart.plan!.target, '1:20');
    expect(smart.selectedMedia.keys, ['1:20']);
    expect(smart.sampleReady, true);
    expect(api.saves, 2);
    owner.dispose();
  });
}
