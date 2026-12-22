import 'dart:io';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_platform_interface.dart';
import 'package:flauncher/playback/serial_progress.dart';
import 'package:flauncher/playback/episode_binding.dart';
import 'package:flauncher/playback/episodic_parser.dart';
import 'package:flauncher/playback/manual_episode_assignment.dart';
import 'package:flauncher/playback/movie_watch_state.dart';
import 'package:flauncher/playback/playback_controller.dart';
import 'package:flauncher/playback/local_range_proxy.dart';
import 'package:flauncher/playback/resource.dart';
import 'package:flauncher/models/content_item.dart';
import '../support/wait.dart';

const show = ContentItem(
    id: 'tmdb:tv:1',
    isTv: true,
    title: 'show',
    overview: '',
    date: '2026-01-01');
ShareFile f(String fid) => ShareFile(
    share: const ShareCandidate(shareId: 'share', name: 'show'),
    id: fid,
    parentId: 'p',
    name: 'S01E07.mkv',
    size: 1000);
SerialProgressContext ctx(
    {String profile = 'dad',
    ContentItem content = show,
    int? season = 1,
    int episode = 7,
    String fid = 'a',
    bool confirmed = true,
    bool manual = false}) {
  final file = f(fid),
      b = EpisodeSourceBinding(
          contentKey: content.key,
          kind: 'tv',
          share: file.share,
          directoryFid: 'p',
          directoryPath: '',
          confirmed: confirmed);
  final l = EpisodeLocator(
      confidence: EpisodeConfidence.high,
      scheme: 'season_episode',
      season: season,
      episodes: [episode]);
  return SerialProgressContext.forFile(
      profile: profile,
      content: content,
      file: file,
      binding: b,
      unit: EpisodeUnit(l, [EpisodeSnapshotFile(file)]),
      assignment: manual
          ? ManualEpisodeAssignment(
              contentKey: content.key,
              kind: 'tv',
              season: season,
              episode: episode,
              file: file)
          : null);
}

class FailingPrefs extends InMemorySharedPreferencesStore {
  bool fail = false;
  FailingPrefs() : super.empty();
  @override
  Future<bool> setValue(String type, String key, Object value) async {
    if (fail) return false;
    return super.setValue(type, key, value);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => SharedPreferences.setMockInitialValues({}));
  test(
      'automatic and manual same slot share progress and source change preserves it',
      () async {
    final s = MovieWatchStateStore(await SharedPreferences.getInstance());
    await s.recordSerial(ctx(),
        positionMs: 600000, durationMs: 3600000, resourceId: 'a');
    expect(ctx().key, ctx(manual: true, fid: 'b').key);
    expect(s.getSerial(ctx(manual: true, fid: 'b'))!.resumeMs, 570000);
  });
  test(
      'normal save and app store reconstruction keep episode progress independently',
      () async {
    final prefs = await SharedPreferences.getInstance(),
        s = MovieWatchStateStore(prefs);
    await s.recordSerial(ctx(),
        positionMs: 600000, durationMs: 3600000, resourceId: 'a');
    await s.recordSerial(ctx(episode: 8),
        positionMs: 800000, durationMs: 3600000, resourceId: 'b');
    final restored = MovieWatchStateStore(prefs);
    expect(restored.getSerial(ctx())!.resumeMs, 570000);
    expect(restored.getSerial(ctx(episode: 8))!.resumeMs, 770000);
  });
  test('profile/show/season/episode keys isolate', () {
    const other = ContentItem(
        id: 'tmdb:tv:2',
        isTv: true,
        title: 'show',
        overview: '',
        date: '2026-01-01');
    final keys = [
      ctx().key,
      ctx(profile: 'mom').key,
      ctx(content: other).key,
      ctx(season: 2).key,
      ctx(episode: 8).key
    ];
    expect(keys.toSet().length, 5);
  });
  test('unconfirmed and unknown-season automatic files do not cross merge', () {
    expect(ctx(confirmed: false).logical, false);
    expect(ctx(season: null).logical, false);
    expect(ctx(season: null).key, isNot(ctx(season: null, fid: 'b').key));
    expect(ctx(manual: true, season: null).logical, true);
    expect(ctx(manual: true, season: null).key,
        isNot(ctx(manual: true, season: 1).key));
  });
  test('date/issue/part/variant isolate without guessed season', () {
    const item = ContentItem(
        id: 'tmdb:tv:3',
        isTv: true,
        kind: 'variety',
        title: 'variety',
        overview: '',
        date: '2026-01-01');
    String k(String scheme, {String? part, String? variant, String fid = 'a'}) {
      final file = f(fid),
          b = EpisodeSourceBinding(
              contentKey: item.key,
              kind: 'variety',
              share: file.share,
              directoryFid: 'p',
              directoryPath: '',
              confirmed: true);
      return SerialProgressContext.forFile(
          profile: 'dad',
          content: item,
          file: file,
          binding: b,
          unit: EpisodeUnit(
              EpisodeLocator(
                  confidence: EpisodeConfidence.high,
                  scheme: scheme,
                  date: scheme == 'date' ? '2026-10-09' : null,
                  issue: scheme == 'issue' ? '9' : null,
                  part: part,
                  variant: variant),
              [EpisodeSnapshotFile(file)])).key;
    }

    expect(k('date'), k('date', fid: 'b'));
    expect(k('date'), isNot(k('issue')));
    expect(
        [
          k('date'),
          k('date', part: '上'),
          k('date', part: '下'),
          k('date', variant: '加更')
        ].toSet().length,
        4);
  });
  test('multi-episode files remain local and never generate offsets', () {
    final file = f('a');
    final b = EpisodeSourceBinding(
        contentKey: show.key,
        kind: 'tv',
        share: file.share,
        directoryFid: 'p',
        directoryPath: '',
        confirmed: true);
    final c = SerialProgressContext.forFile(
        profile: 'dad',
        content: show,
        file: file,
        binding: b,
        unit: EpisodeUnit(
            const EpisodeLocator(
                confidence: EpisodeConfidence.high,
                scheme: 'season_episode',
                season: 1,
                episodes: [7, 8]),
            [EpisodeSnapshotFile(file)]));
    expect(c.logical, false);
  });
  test(
      'invalid position or duration never saved; completion and 30s rollback unchanged',
      () async {
    final s = MovieWatchStateStore(await SharedPreferences.getInstance());
    for (final p in [-1, 4000000])
      await s.recordSerial(ctx(),
          positionMs: p, durationMs: 3600000, resourceId: 'a');
    await s.recordSerial(ctx(),
        positionMs: 600000, durationMs: 0, resourceId: 'a');
    expect(s.getSerial(ctx()), isNull);
    await s.recordSerial(ctx(),
        positionMs: 3500000, durationMs: 3600000, resourceId: 'a');
    expect(s.getSerial(ctx())!.resumeMs, 0);
    await s.recordSerial(ctx(episode:8),positionMs:600000,durationMs:3600000,resourceId:'a',completed:true);
    expect(s.getSerial(ctx(episode:8))!.watched,true);
    expect(s.getSerial(ctx(episode:8))!.resumeMs,0);
  });
  test('persistence rejection rolls back both store and preferences cache',
      () async {
    final platform = FailingPrefs();
    SharedPreferencesStorePlatform.instance = platform;
    final prefs = await SharedPreferences.getInstance(),
        s = MovieWatchStateStore(prefs);
    await s.recordSerial(ctx(),
        positionMs: 600000, durationMs: 3600000, resourceId: 'a');
    platform.fail = true;
    await expectLater(
        s.recordSerial(ctx(),
            positionMs: 800000, durationMs: 3600000, resourceId: 'b'),
        throwsStateError);
    expect(s.getSerial(ctx())!.positionMs, 600000);
    expect(MovieWatchStateStore(prefs).getSerial(ctx())!.positionMs, 600000);
  });
  test('corrupt serial schema preserved and cannot overwrite movie legacy data',
      () async {
    SharedPreferences.setMockInitialValues(
        {'serial-watch-v1': 'broken', 'movie-watch-v2': '[]'});
    final p = await SharedPreferences.getInstance(),
        s = MovieWatchStateStore(p);
    await expectLater(
        s.recordSerial(ctx(),
            positionMs: 600000, durationMs: 3600000, resourceId: 'a'),
        throwsStateError);
    expect(p.getString('serial-watch-v1'), 'broken');
    expect(p.getString('movie-watch-v2'), '[]');
  });
  test(
      'actual controller position intent/result persists only captured matching URI',
      () async {
    final root = await Directory.systemTemp.createTemp('serial-resume-test-');
    final binding =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    binding.setMockMethodCallHandler(
        const MethodChannel('plugins.flutter.io/path_provider'),
        (call) async => root.path);
    final prefs = await SharedPreferences.getInstance(),
        watch = MovieWatchStateStore(prefs);
    final service = PlaybackController(prefs, watch);
    final positions = <int>[];
    var wrong = false, completionOnly = false, correctDuringPlayback = false;
    binding.setMockMethodCallHandler(PlaybackController.platform, (call) async {
      if (call.method == 'playVideo') {
        positions.add(call.arguments['position']);
        if(correctDuringPlayback) await watch.markSerial(ctx(episode:9),false);
        if(completionOnly) return {'uri':wrong?'http://127.0.0.1/wrong':call.arguments['uri'],'completed':true};
        return {
          'uri': wrong ? 'http://127.0.0.1/wrong' : call.arguments['uri'],
          'position': 600000,
          'duration': 3600000
        };
      }
      return true;
    });
    late ResolvedMedia media;
    media = ResolvedMedia(
        file: f('a'),
        upstream: Uri.parse('http://127.0.0.1:1/unused'),
        headers: const {},
        refresh: (_) async => media);
    try {
      await service.play(media.file,
          preparedMedia: media, serialProgress: ctx());
      await service.play(media.file,
          preparedMedia: media, serialProgress: ctx(manual: true, fid: 'b'));
      expect(positions, [0, 570000]);
      final previousConfirmed=service.confirmedSerialPlayback;
      expect(previousConfirmed?.resourceId,media.file.identity.id);
      await watch.hideContinue('dad',show);
      wrong = true;
      await service.play(media.file,
          preparedMedia: media, serialProgress: ctx(episode: 8));
      expect(watch.getSerial(ctx(episode: 8)), isNull);
      expect(service.confirmedSerialPlayback,same(previousConfirmed));
      expect(watch.isContinueHidden('dad',show),true);
      completionOnly=true;
      await service.play(media.file,preparedMedia:media,serialProgress:ctx(episode:8));
      expect(watch.isSerialWatched(ctx(episode:8)),false);
      wrong=false;
      await service.play(media.file,preparedMedia:media,serialProgress:ctx(episode:8));
      expect(watch.isSerialWatched(ctx(episode:8)),true);
      expect(watch.getSerial(ctx(episode:8)),isNull);
      expect(service.confirmedSerialPlayback, isNot(same(previousConfirmed)));
      expect(service.confirmedSerialPlayback?.contextKey,ctx(episode:8).key);
      expect(watch.isContinueHidden('dad',show),false);
      correctDuringPlayback=true;
      await service.play(media.file,preparedMedia:media,serialProgress:ctx(episode:9));
      expect(watch.isSerialWatched(ctx(episode:9)),false);
    } finally {
      service.dispose();
      await Future<void>.delayed(const Duration(milliseconds: 50));
      binding.setMockMethodCallHandler(PlaybackController.platform, null);
      binding.setMockMethodCallHandler(
          const MethodChannel('plugins.flutter.io/path_provider'), null);
      // dispose closes fixture streams asynchronously; retry only Windows
      // sharing violations, never hide receipt assertions or other IO errors.
      assert(root.parent.resolveSymbolicLinksSync().toLowerCase()==Directory.systemTemp.resolveSymbolicLinksSync().toLowerCase());
      assert(root.uri.pathSegments.where((s)=>s.isNotEmpty).last.startsWith('serial-resume-test-'));
      for(var attempt=0;attempt<10;attempt++) {
        try {await deleteWhenReleased(root);break;}
        on FileSystemException catch(error) {
          if(error.osError?.errorCode!=32 || attempt==9) rethrow;
          await Future<void>.delayed(const Duration(milliseconds:50));
        }
      }
    }
  });
  test(
      'proxy request failure followed by player return is not a resource-health failure',
      () async {
    final root = await Directory.systemTemp.createTemp('player-return-health-');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(
        const MethodChannel('plugins.flutter.io/path_provider'),
        (_) async => root.path);
    final old = HttpOverrides.current;
    HttpOverrides.global = null;
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((q) async {
      q.response.statusCode = 206;
      q.response.contentLength = 1000;
      q.response.headers.set('Content-Range', 'bytes 1-1000/1000');
      q.response.add(List.filled(1000, 0));
      await q.response.close();
    });
    final prefs = await SharedPreferences.getInstance(),
        service = PlaybackController(prefs, MovieWatchStateStore(prefs));
    late ResolvedMedia media;
    media = ResolvedMedia(
        file: f('a'),
        upstream: Uri.parse('http://127.0.0.1:${server.port}/fixture'),
        headers: const {},
        refresh: (_) async => media);
    messenger.setMockMethodCallHandler(PlaybackController.platform,
        (call) async {
      if (call.method != 'playVideo') return true;
      final client = HttpClient();
      var failed = false;
      try {
        final q = await client.getUrl(Uri.parse(call.arguments['uri']));
        q.headers.set('Range', 'bytes=0-999');
        final response = await q.close();
        await response.drain();
      } catch (_) {
        failed = true;
      } finally {
        client.close(force: true);
      }
      expect(failed, true);
      return {
        'uri': call.arguments['uri'],
        'position': 600000,
        'duration': 3600000
      };
    });
    try {
      await service.play(media.file,
          preparedMedia: media, serialProgress: ctx());
      expect(
          await service.discoveryStorage
              .read('health:${media.file.identity.id}'),
          isNull);
      expect(service.watch.getSerial(ctx())!.positionMs, 600000);
    } finally {
      service.dispose();
      await Future<void>.delayed(const Duration(milliseconds: 100));
      await server.close(force: true);
      HttpOverrides.global = old;
      messenger.setMockMethodCallHandler(PlaybackController.platform, null);
      messenger.setMockMethodCallHandler(
          const MethodChannel('plugins.flutter.io/path_provider'), null);
      await deleteWhenReleased(root);
    }
  });
}
