import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:flauncher/playback/episode_binding.dart';
import 'package:flauncher/playback/movie_watch_state.dart';
import 'package:flauncher/playback/pansou.dart';
import 'package:flauncher/playback/playback_controller.dart';
import 'package:flauncher/playback/playback_end.dart';
import 'package:flauncher/playback/local_range_proxy.dart';
import 'package:flauncher/playback/resource.dart';
import 'package:flauncher/playback/serial_content_controller.dart';
import 'package:flauncher/playback/serial_progress.dart';
import 'package:flauncher/models/content_item.dart';
import 'package:flauncher/widgets/next_episode_dialog.dart';
import 'package:flauncher/widgets/tv_tile.dart';
import 'package:flauncher/widgets/serial_content_page.dart';
import 'v2/serial_progress_association_test.dart' as serial;

/// Plays instantly; [ends] says how each playback ends, null for leaving early.
class Player extends serial.LocalPlayback {
  final played = <String>[];
  final offered = <bool>[];
  final List<PlaybackEnd?> ends;
  PlaybackEnd? _last;
  void Function()? whilePlaying;
  Player(super.p, super.w, super.b, this.ends);
  @override
  PlaybackEnd? takePlaybackEnd() {
    final end = _last;
    _last = null;
    return end;
  }
  @override
  Future<void> play(ShareFile f, {ContentItem? movie, String? profileId, ResolvedMedia? preparedMedia, SerialProgressContext? serialProgress}) async {
    played.add(f.name);
    offered.add(hasNextEpisode);
    hasNextEpisode = false;
    _last = ends.isEmpty ? null : ends.removeAt(0);
    whilePlaying?.call();
    whilePlaying = null;
  }
}

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({'personalization.v1': '{"active":"dad","profiles":[{"id":"dad","name":"甲"}]}'}));

  test('only an end near the end of the file continues', () {
    expect(PlaybackEnd.of({'completed': true, 'position': 2700000, 'duration': 2700000})?.nextAsked, false);
    expect(PlaybackEnd.of({'completed': true, 'position': 2705000, 'duration': 2700000}), isNotNull);
    expect(PlaybackEnd.of({'completed': true, 'position': 900000, 'duration': 2700000}), isNull);
    expect(PlaybackEnd.of({'completed': true}), isNull);
    expect(PlaybackEnd.of({'completed': true, 'position': 0, 'duration': 0}), isNull);
    expect(PlaybackEnd.of({'completed': true, 'next': true})?.nextAsked, true);
  });

  Future<Player> open(WidgetTester t, List<PlaybackEnd?> ends, {int count = 12, List<String>? names, bool smart = false}) async {
    t.view.physicalSize = const Size(1920, 1080);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.resetPhysicalSize);
    addTearDown(t.view.resetDevicePixelRatio);
    final p = await SharedPreferences.getInstance(), w = MovieWatchStateStore(p);
    var b = serial.source('B', explicit: true, count: count, names: names);
    if (smart) {
      b = EpisodeSourceBinding.fromJson({...b.toJson(), 'directoryFid': 'smart:${serial.subject.key}',
        'preparedSlots': {for (var i = 0; i < b.snapshot.length; i++) b.snapshot[i].file.identity.id: '1:${i + 1}'}});
    }
    final store = EpisodeBindingStore(p, profile: 'dad');
    await store.save(serial.subject.key, [b]);
    final model = SerialContentController(serial.subject, store,
        search: (_, __) async => [], read: (_, __, ___, ____) async => throw StateError('No IO'));
    final player = Player(p, w, b, ends);
    await t.pumpWidget(MultiProvider(providers: [
      ChangeNotifierProvider.value(value: w),
      ChangeNotifierProvider<PlaybackController>.value(value: player),
    ], child: MaterialApp(home: Scaffold(body: SerialContentPage(content: serial.subject, controller: model,
        embedded: true, detailPresentation: true, startController: false, autoDiscover: false)))));
    await t.pumpAndSettle();
    return player;
  }

  Future<void> close(WidgetTester t, Player player) async {
    await t.pumpWidget(const SizedBox());
    player.dispose();
    await t.pump(const Duration(seconds: 10));
  }

  Future<void> tapEpisode(WidgetTester t) async {
    t.widgetList<TvTile>(find.ancestor(of: find.text('01').first, matching: find.byType(TvTile))).first.focusNode?.requestFocus();
    await t.pump();
    await t.tap(find.text('01').first);
    await t.pump();
    await t.pump(const Duration(milliseconds: 300));
  }

  testWidgets('an episode played to its end counts down and plays the next one', (t) async {
    final player = await open(t, [const PlaybackEnd(), null]);
    await tapEpisode(t);
    expect(player.played, ['S01E01.mp4']);
    expect(player.offered, [true]);
    expect(find.text('5 秒后播放下一集'), findsOneWidget);
    await t.pump(const Duration(seconds: 3));
    expect(player.played.length, 1);
    await t.pump(const Duration(seconds: 2));
    await t.pumpAndSettle();
    expect(player.played, ['S01E01.mp4', 'S01E02.mp4']);
    expect(find.textContaining('秒后播放下一集'), findsNothing);
    // Coming back, OK goes on with episode 2.
    expect(FocusManager.instance.primaryFocus?.debugLabel, startsWith('Serial unit:'));
    expect(find.descendant(of: find.byWidgetPredicate((w) => w is TvTile && w.focusNode?.hasFocus == true),
        matching: find.textContaining('02')), findsOneWidget);
    await close(t, player);
  });

  testWidgets('a copy replaced while the episode before it played is the one that plays next', (t) async {
    final player = await open(t, [const PlaybackEnd(nextAsked: true), null], smart: true);
    player.whilePlaying = () {
      final old = player.quark.binding.snapshot[1].file;
      final now = ShareFile(share: old.share, id: 'again', parentId: old.parentId, name: 'again.S01E02.mp4',
          path: '/fixture/again.S01E02.mp4', size: old.size, duration: old.duration, modified: old.modified);
      player.quark.binding.snapshot[1] = EpisodeSnapshotFile(now);
      player.smartPreparations.values.single.selectedMedia['1:2'] = now;
    };
    await tapEpisode(t);
    await t.pumpAndSettle();
    expect(player.played, ['S01E01.mp4', 'again.S01E02.mp4']);
    await close(t, player);
  });

  testWidgets('Back cancels the countdown', (t) async {
    final player = await open(t, [const PlaybackEnd()]);
    await tapEpisode(t);
    await t.binding.handlePopRoute();
    await t.pump(const Duration(seconds: 8));
    await t.pumpAndSettle();
    expect(player.played, ['S01E01.mp4']);
    await close(t, player);
  });

  testWidgets('asked for in the player, the next one starts without a countdown', (t) async {
    final player = await open(t, [const PlaybackEnd(nextAsked: true), null]);
    await tapEpisode(t);
    await t.pumpAndSettle();
    expect(player.played, ['S01E01.mp4', 'S01E02.mp4']);
    await close(t, player);
  });

  testWidgets('leaving early starts nothing', (t) async {
    final early = await open(t, [null]);
    await tapEpisode(t);
    await t.pumpAndSettle();
    expect(early.played, ['S01E01.mp4']);
    await close(t, early);
  });

  testWidgets('a missing next episode is never skipped', (t) async {
    final gap = await open(t, [const PlaybackEnd()], names: ['S01E01.mp4', 'S01E03.mp4', 'S01E04.mp4']);
    await tapEpisode(t);
    await t.pumpAndSettle();
    expect(gap.offered, [false]);
    expect(gap.played, ['S01E01.mp4']);
    await close(t, gap);
  });

  testWidgets('a gap does not lead into the next season, a finished season does', (t) async {
    final gap = await open(t, [const PlaybackEnd()], names: ['S01E01.mp4', 'S01E03.mp4', 'S02E01.mp4']);
    await tapEpisode(t);
    await t.pumpAndSettle();
    expect(gap.offered, [false]);
    expect(gap.played, ['S01E01.mp4']);
    await close(t, gap);
  });

  testWidgets('the last episode of a season leads to the next season', (t) async {
    final over = await open(t, [const PlaybackEnd(nextAsked: true), null], names: ['S01E01.mp4', 'S02E01.mp4']);
    await tapEpisode(t);
    await t.pumpAndSettle();
    expect(over.played, ['S01E01.mp4', 'S02E01.mp4']);
    await close(t, over);
  });

  testWidgets('leaving the app during the countdown plays nothing', (t) async {
    bool? answer;
    await t.pumpWidget(MaterialApp(home: Builder(builder: (c) => TextButton(
        onPressed: () async => answer = await showNextEpisodeCountdown(c, '第1季 第2集'), child: const Text('go')))));
    await t.tap(find.text('go'));
    await t.pump();
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    await t.pump(const Duration(seconds: 6));
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await t.pumpAndSettle();
    expect(answer, false);
  });
}
