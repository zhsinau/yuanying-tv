import 'dart:async';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:flauncher/playback/episode_binding.dart';
import 'package:flauncher/playback/movie_watch_state.dart';
import 'package:flauncher/playback/pansou.dart';
import 'package:flauncher/playback/quark_workspace.dart';
import 'package:flauncher/playback/search_provider.dart';
import 'package:flauncher/playback/smart_preparation_service.dart';
import 'smart_prepare_integration_test.dart' as base;
import 'final_resolver_test.dart' as f;

class HeldSource extends base.Source {
  Completer<void>? gate;
  final entered = Completer<void>();
  @override
  Future<List<SearchResource>> search(SearchQuery q,
      {Cancellation? cancellation}) async {
    final waiting = gate;
    if (waiting != null) {
      if (!entered.isCompleted) entered.complete();
      void cancel() { if (!waiting.isCompleted) waiting.complete(); }
      cancellation?.attach(cancel);
      try { await waiting.future; cancellation?.check(); }
      finally { cancellation?.detach(cancel); }
    }
    return super.search(q, cancellation: cancellation);
  }
}

Future<void> until(bool Function() done) async {
  for (var i = 0; i < 200 && !done(); i++) { await pumpEventQueue(); }
  expect(done(), isTrue);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  for (final confirmed in [false, true]) {
    test('known new episodes publish before cross-source completion; confirmed=$confirmed', () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final api = base.Api()..lastEpisode = 19;
      final memory = f.Memory();
      await memory.write('${QuarkWorkspace.registryKey}:fixture-account',
          {'rootFid': 'root', 'jobs': {}});
      final source = HeldSource();
      final controller = base.Controller(prefs, MovieWatchStateStore(prefs), api, memory, source: source);
      final smart = SmartPreparationService(controller, base.work, EpisodeBindingStore(prefs));
      final owner = Object();
      final stages = <String>[];
      smart.addListener(() => stages.add(smart.discoveryStatus));
      smart.attachView(owner);
      try {
        await smart.prepare(slot: '1:19');
        if (confirmed) {
          await smart.onWatch('watch', smart.plan!.revision, 300000);
          await smart.batch?.completion;
        }
        final before = api.saves;
        api.lastEpisode = 21;
        source.gate = Completer<void>();
        final scan = smart.discover(owner: owner);
        await source.entered.future;
        expect(smart.discovering, isTrue);
        expect(smart.choices.keys, containsAll(['1:20', '1:21']));
        expect(stages, contains('正在复查已知资源目录 1/1'));
        expect(smart.discoveryStatus, '正在搜索其他来源 0/1');
        if (confirmed) {
          await until(() => smart.selectedMedia.containsKey('1:21'));
          expect(api.saves, before + 2);
        } else {
          expect(api.saves, before);
        }
        expect(memory.data[smart.key]!['discoveryComplete'], isFalse);
        source.gate!.complete();
        await scan;
        await smart.batch?.completion;
        expect(api.saves, confirmed ? before + 2 : before);
        expect(smart.selectedMedia, contains('1:19'));
        expect(stages, contains('其他来源搜索 1/1 · fixture：找到候选'));
        expect(stages.any((s) => s.startsWith('核查其他来源目录 · 候选 1/1')), isTrue);
      } finally {
        smart.detachView(owner);
        await smart.batch?.completion;
        controller.dispose();
      }
    });
  }

  test('leaving during cross-source search preserves published new episodes without cloud writes', () async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final api = base.Api()..lastEpisode = 19;
    final memory = f.Memory();
    final source = HeldSource();
    final controller = base.Controller(prefs, MovieWatchStateStore(prefs), api, memory, source: source);
    final store = EpisodeBindingStore(prefs);
    final smart = SmartPreparationService(controller, base.work, store);
    final owner = Object();
    smart.attachView(owner);
    try {
      await smart.discover(owner: owner);
      api.lastEpisode = 21;
      source.gate = Completer<void>();
      final scan = smart.discover(owner: owner);
      await source.entered.future;
      expect(smart.choices, contains('1:21'));
      smart.detachView(owner);
      await scan;
      expect(smart.discovering, isFalse);
      expect(api.saves, 0);
      final restored = SmartPreparationService(controller, base.work, store);
      await restored.restore();
      expect(restored.choices.keys, containsAll(['1:19', '1:20', '1:21']));
      expect(restored.plan, isNull);
      expect(restored.discoveryComplete, isFalse);
    } finally {
      smart.detachView(owner);
      controller.dispose();
    }
  });
}
