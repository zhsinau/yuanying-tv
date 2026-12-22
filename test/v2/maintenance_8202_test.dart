import 'dart:io';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:flauncher/models/content_item.dart';
import 'package:flauncher/playback/discovery_storage.dart';
import 'package:flauncher/playback/movie_watch_state.dart';
import 'package:flauncher/playback/playback_controller.dart';
import 'package:flauncher/playback/quark_resolver.dart';
import 'package:flauncher/playback/resource.dart';
import 'package:flauncher/playback/pansou.dart';
import 'package:flauncher/playback/local_range_proxy.dart';
import 'package:flauncher/playback/episode_binding.dart';
import 'package:flauncher/playback/serial_progress.dart';
import 'package:flauncher/widgets/serial_manual_rescue.dart';
import 'package:flauncher/widgets/episode_display_label.dart';
import 'v244_manual_rescue_test.dart' show box, moov, RealHttp;
import '../support/wait.dart';
import '../support/native_verify.dart';

const show = ContentItem(
    id: 'douban:show',
    isTv: true,
    title: 'fixture',
    overview: '',
    date: '2026');
ShareFile file(String id,
        {String parent = 'folder',
        String share = 'share',
        String name = '01.mp3',
        int size = 5000}) =>
    ShareFile(
        share: ShareCandidate(shareId: share, name: 'fixture'),
        id: id,
        parentId: parent,
        name: name,
        size: size);

class PermissionQuark extends QuarkShareResolver {
  List<ShareFile> rows = [];
  Uri? upstream;
  @override
  Future<String?> workspaceAccount() async => 'account';
  @override
  Future<SerialDirectoryListing> listSerialDirectory(
          ShareCandidate s, String p, String path, Cancellation t,
          {int maxPages = 4}) async =>
      SerialDirectoryListing(rows);
  @override
  Future<ResolvedMedia> resolveManualFile(ShareFile f, Cancellation t) async =>
      ResolvedMedia(
          file: f,
          upstream: upstream!,
          headers: {},
          refresh: (_) async => throw StateError('unused'));
}

class PermissionPlayback extends PlaybackController {
  final PermissionQuark api;
  final ResourceDiscoveryStorage disk;
  bool receipt = true;
  int starts = 0;
  PermissionPlayback(super.preferences, super.watch, this.api, this.disk);
  @override
  QuarkShareResolver get quark => api;
  @override
  ResourceDiscoveryStorage get discoveryStorage => disk;
  @override
  Future<void> play(ShareFile f,
      {ContentItem? movie,
      String? profileId,
      ResolvedMedia? preparedMedia,
      SerialProgressContext? serialProgress}) async {
    starts++;
    if (receipt && serialProgress != null)
      await watch.recordSerial(serialProgress,
          positionMs: 12000, durationMs: 3600000, resourceId: f.identity.id);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => SharedPreferences.setMockInitialValues({}));
  const channel = MethodChannel('ltv/playback');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  setUp(() => messenger.setMockMethodCallHandler(channel, fakePlaybackPlatform));
  tearDown(() => messenger.setMockMethodCallHandler(channel, null));
  test(
      'folder permission isolates account profile work share parent and excludes audio directories owned files',
      () {
    final a = file('a'), b = file('b');
    final k = manualFolderPermissionKey(a, 'p', 'work', 'acct');
    expect(k, manualFolderPermissionKey(b, 'p', 'work', 'acct'));
    for (final other in [
      manualFolderPermissionKey(b, 'other', 'work', 'acct'),
      manualFolderPermissionKey(b, 'p', 'other', 'acct'),
      manualFolderPermissionKey(b, 'p', 'work', 'other'),
      manualFolderPermissionKey(
          file('b', parent: 'other'), 'p', 'work', 'acct'),
      manualFolderPermissionKey(file('b', share: 'other'), 'p', 'work', 'acct')
    ]) expect(other, isNot(k));
    expect(
        manualFolderPermissionKey(
            file('b', name: 'audio.flac'), 'p', 'work', 'acct'),
        isNull);
    expect(manualFolderPermissionKey(a, 'p', 'work', null), isNull);
  });
  test(
      'display strips quality only with explicit episode tokens; ambiguity keeps safe name',
      () {
    for (final entry in {
      '01.4K.HDR.mkv': '01',
      '02-1080p.mp4': '02',
      'Title.S06E07.2160p.mkv': '07',
      '第03集.HDR.mp3': '03',
      'Episode 8.mp4': '08',
      '47.mp3': '47'
    }.entries) expect(tvEpisodeDisplayLabel(entry.key), entry.value);
    for (final stem in [
      '4K.HDR',
      '1080p',
      '2160p',
      '2026.4K',
      'H265',
      '01-02.4K',
      '127 kbps',
      'unknown.HDR'
    ]) expect(tvEpisodeDisplayLabel('$stem.mkv'), stem);
    expect(tvEpisodeDisplayLabel('quality.mkv', episodes: [2]), '02');
    expect(tvEpisodeDisplayLabel('quality.mkv', episodes: [2, 3]), '02–03');
  });
  for (final receipt in [true, false]) {
    test(
        'real video probe establishes folder permission only with fresh saved playback receipt=$receipt',
        () => HttpOverrides.runWithHttpOverrides(() async {
              final root =
                  await Directory.systemTemp.createTemp('permission8202');
              final prefs = await SharedPreferences.getInstance();
              final disk =
                      ResourceDiscoveryStorage(directory: () async => root),
                  api = PermissionQuark();
              final service = PermissionPlayback(
                  prefs, MovieWatchStateStore(prefs), api, disk)
                ..receipt = receipt;
              final bytes = [
                ...box('ftyp', [...List.filled(16, 0)]),
                ...box('moov', moov('vide')),
                ...box('mdat', List.filled(5000, 0))
              ];
              var payload = bytes;
              final a = file('a', size: bytes.length),
                  b = file('b', name: '02.mp3', size: bytes.length);
              api.rows = [a, b];
              final server =
                  await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
              server.listen((q) async {
                final m = RegExp(r'bytes=(\d+)-(\d+)')
                    .firstMatch(q.headers.value('range')!)!;
                final start = int.parse(m[1]!), end = int.parse(m[2]!);
                q.response.statusCode = 206;
                q.response.headers
                    .set('content-range', 'bytes $start-$end/${bytes.length}');
                q.response.contentLength = end - start + 1;
                q.response.add(payload.sublist(start, end + 1));
                await q.response.close();
              });
              api.upstream = Uri.parse('http://127.0.0.1:${server.port}/video');
              try {
                final progress = SerialProgressContext.forFile(
                    profile: 'p', content: show, file: a);
                if (!receipt)
                  await service.watch.recordSerial(progress,
                      positionMs: 12000,
                      durationMs: 3600000,
                      resourceId: a.identity.id);
                await manualVideoPlay(service, a, Cancellation(),
                    serialProgress: progress);
                expect(
                    await manualVideoAllowed(service, b,
                        profile: 'p', content: show.key),
                    receipt);
                expect(await manualVideoKnown(service, b),
                    false); // permission never becomes video proof
                expect(
                    await manualVideoAllowed(service, b,
                        profile: 'other', content: show.key),
                    false);
                if (receipt) {
                  final other = PermissionPlayback(
                      prefs,
                      MovieWatchStateStore(prefs),
                      api,
                      ResourceDiscoveryStorage(directory: () async => root));
                  expect(
                      await manualVideoAllowed(other, b,
                          profile: 'p', content: show.key),
                      true);
                  other.dispose();
                  payload = [
                    ...box('ftyp', [...List.filled(16, 0)]),
                    ...box('moov', moov('soun')),
                    ...box('mdat', List.filled(5000, 0))
                  ];
                  await expectLater(
                      manualVideoPlay(service, b, Cancellation(),
                          serialProgress: SerialProgressContext.forFile(
                              profile: 'p', content: show, file: b)),
                      throwsA(isA<PlaybackFailure>()));
                  expect(service.starts, 1);
                  expect(await manualVideoKnown(service, b), false);
                }
              } finally {
                service.dispose();
                await server.close(force: true);
                await deleteWhenReleased(root);
              }
            }, RealHttp()));
  }
}
