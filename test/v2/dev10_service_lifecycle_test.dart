import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:flauncher/models/content_item.dart';
import 'package:flauncher/playback/smart_preparation_service.dart';
import 'package:flauncher/playback/episode_binding.dart';
import 'package:flauncher/playback/movie_watch_state.dart';
import 'package:flauncher/playback/resource.dart';
import 'package:flauncher/playback/pansou.dart';
import 'package:flauncher/playback/search_provider.dart';
import 'package:flauncher/widgets/variety_catalogue.dart';
import 'smart_prepare_integration_test.dart' as base;
import 'final_resolver_test.dart' as f;
import 'dev9_upgrade_integration_test.dart' as upgrade;
import 'package:flauncher/playback/quark_workspace.dart';

const programme = ContentItem(
    id: 'variety-fixture',
    title: '测试节目',
    date: '2026',
    kind: 'variety',
    isTv: true,
    overview: '');
const share =
    ShareCandidate(shareId: 'variety-fixture-share', name: '测试节目 2026 4K');

class Api extends base.Api {
  int lastIssue = 2, reads = 0;
  @override
  Future<SerialDirectoryListing> listSerialDirectory(
      ShareCandidate s, String parent, String path, Cancellation t,
      {int maxPages = 4}) async {
    t.check();
    reads++;
    return SerialDirectoryListing([
      for (var i = 1; i <= lastIssue; i++)
        ShareFile(
            share: s,
            id: 'issue$i',
            parentId: parent,
            name: '测试节目 第$i期 2026090$i.mkv',
            path: '$path/测试节目 第$i期.mkv',
            size: 4000000000,
            duration: 5000,
            videoWidth: 3840)
    ]);
  }
}

class Source implements SearchProvider {
  int calls = 0, cancels = 0;
  bool block = false;
  Completer<void>? entered, gate;
  @override
  String get id => 'fixture';
  @override
  Future<List<SearchResource>> search(SearchQuery q,
      {Cancellation? cancellation}) async {
    calls++;
    if (entered != null && !entered!.isCompleted) entered!.complete();
    void abort() {
      cancels++;
    }

    cancellation?.attach(abort);
    try {
      if (block) await gate!.future;
      cancellation?.check();
      return [
        SearchResource(
            title: share.name,
            shareUrl: Uri.parse('https://pan.quark.cn/s/${share.shareId}'),
            providerId: id)
      ];
    } finally {
      cancellation?.detach(abort);
    }
  }
}

Future<
    ({
      SmartPreparationService smart,
      base.Controller controller,
      Api api,
      Source source,
      f.Memory memory
    })> fixture() async {
  SharedPreferences.setMockInitialValues({});
  final prefs = await SharedPreferences.getInstance(),
      api = Api(),
      source = Source(),
      memory = f.Memory();
  final controller = base.Controller(
      prefs, MovieWatchStateStore(prefs), api, memory,
      source: source);
  return (
    smart: SmartPreparationService(
        controller, programme, EpisodeBindingStore(prefs)),
    controller: controller,
    api: api,
    source: source,
    memory: memory
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  testWidgets(
      'ignored source cancellation completes coordinator and removes its deadline timer',
      (tester) async {
    final source = Source()
      ..block = true
      ..gate = Completer<void>();
    final chain = SearchProviderChain([source],
            searchTimeout: const Duration(seconds: 10)),
        token = Cancellation();
    final f = chain.discover(const SearchQuery('测试节目'), token),
        check = expectLater(f, throwsA(anything));
    await tester.pump();
    token.cancel();
    await check;
    expect(source.cancels, 1);
    source.gate!.complete();
    await tester.pump();
  });
  test(
      'unprepared variety persists actual index; reopen uses cache; later increment appends without saves',
      () async {
    final x = await fixture(), o = Object();
    x.smart.attachView(o);
    await x.smart.discoverIfDue(o);
    expect(x.smart.choices.length, 2);
    expect(x.smart.plan, isNull);
    expect(x.controller.preferences.getString('smart.prepare.index'),isNull);
    expect(x.api.saves, 0);
    final reads = x.api.reads;
    x.smart.detachView(o);
    final restored =
            SmartPreparationService(x.controller, programme, x.smart.store),
        other = Object();
    restored.attachView(other);
    await restored.restore();
    expect(restored.choices.length, 2);
    expect(restored.checked, isNotNull);
    expect(restored.plan, isNull);
    await restored.discoverIfDue(other);
    expect(x.api.reads, reads);
    restored.checked = DateTime.now().subtract(const Duration(hours: 1));
    x.api.lastIssue = 3;
    await restored.discoverIfDue(other);
    expect(restored.choices.length, 3);
    expect(x.api.saves, 0);
    restored.detachView(other);
    x.controller.dispose();
  });
  test(
      'page cancellation reaches source child and late discovery cannot erase cached index',
      () async {
    final x = await fixture(), o = Object();
    x.smart.attachView(o);
    await x.smart.discoverIfDue(o);
    final old = x.smart.choices.keys.toSet();
    x.source.block = true;
    x.source.gate = Completer<void>();
    x.source.entered = Completer<void>();
    final pending = x.smart.discover(owner: o);
    await x.source.entered!.future;
    x.smart.detachView(o);
    await pending;
    expect(x.source.cancels, 1);
    expect(x.smart.discovering, false);
    x.source.gate!.complete();
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(x.smart.choices.keys.toSet(), old);
    expect(x.api.saves, 0);
    x.controller.dispose();
  });
  testWidgets(
      'route cover/pop and disposal cancel only page discovery; rebuild does not duplicate',
      (tester) async {
    final x = await tester.runAsync(fixture);
    final a = x!;
    a.source.block = true;
    a.source.entered = Completer<void>();
    a.source.gate = Completer<void>();
    final key = GlobalKey<NavigatorState>();
    await tester.pumpWidget(MaterialApp(
        navigatorKey: key,
        home: Scaffold(
            body: VarietyCatalogue(
                owner: a.smart,
                play: (_) async {},
                details: (_) async {},
                moreResources: () {},
                library: () {}))));
    await tester.pump();
    await tester.pump();
    expect(a.source.calls, 1);
    await tester.pump();
    expect(a.source.calls, 1);
    key.currentState!.push(MaterialPageRoute<void>(
        builder: (_) => const Scaffold(body: Text('next work'))));
    await tester.pumpAndSettle();
    expect(a.source.cancels, 1);
    expect(a.smart.discovering, false);
    a.source.block = false;
    a.source.gate!.complete();
    await tester.pumpAndSettle();
    key.currentState!.pop();
    await tester.pumpAndSettle();
    expect(a.smart.choices.length, 2);
    expect(a.api.saves, 0);
    await tester.pumpWidget(const SizedBox());
    a.controller.dispose();
  });
  testWidgets(
      'native/external playback background cancels catalogue reads and resumes cached discovery',
      (tester) async {
    final x = (await tester.runAsync(fixture))!;
    x.source.block = true;
    x.source.gate = Completer<void>();
    await tester.pumpWidget(MaterialApp(
        home: Scaffold(
            body: VarietyCatalogue(
                owner: x.smart,
                play: (_) async {},
                details: (_) async {},
                moreResources: () {},
                library: () {}))));
    await tester.pumpAndSettle();
    expect(x.source.calls, 1);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    await tester.pump();
    expect(x.source.cancels, 1);
    expect(x.smart.discovering, false);
    expect(x.api.saves, 0);
    x.source.block = false;
    x.source.gate!.complete();
    await tester.pump();
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpAndSettle();
    expect(x.smart.choices.length, 2);
    expect(x.api.saves, 0);
    await tester.pumpWidget(const SizedBox());
    x.controller.dispose();
  });
  test(
      'page detach does not cancel already submitted save or discard its receipt',
      () async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance(),
        memory = f.Memory(),
        api = upgrade.UpgradeApi();
    await memory.write('${QuarkWorkspace.registryKey}:fixture-account',
        {'rootFid': 'root', 'jobs': {}});
    final controller =
            upgrade.Owner(prefs, MovieWatchStateStore(prefs), api, memory),
        smart = SmartPreparationService(
            controller, base.work, EpisodeBindingStore(prefs)),
        owner = Object();
    controller.check.entered = Completer<void>();
    controller.check.gate = Completer<void>();
    smart.attachView(owner);
    final preparing = smart.prepare(slot: '1:26');
    await controller.check.entered!.future;
    expect(api.saves, 1);
    final task = smart.batch!;
    smart.detachView(owner);
    expect(task.token.cancelled, false);
    controller.check.gate!.complete();
    await preparing;
    await task.completion;
    expect(smart.sampleReady, true);
    expect(api.saves, 1);
    expect(smart.store.load(base.work.key).single.snapshot.length, 1);
    controller.playing = true;
    smart.attachView(owner);
    smart.detachView(owner);
    expect(task.token.cancelled, false);
    expect(smart.sampleReady, true);
    controller.dispose();
  });
}
