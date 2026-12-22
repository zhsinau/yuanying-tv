import 'dart:async';
import 'dart:io';
import 'dart:typed_data';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:flauncher/models/content_item.dart';
import 'package:flauncher/playback/resource.dart';
import 'package:flauncher/playback/pansou.dart';
import 'package:flauncher/playback/movie_watch_state.dart';
import 'package:flauncher/playback/local_range_proxy.dart';
import 'package:flauncher/playback/recent_releases.dart';
import 'package:flauncher/playback/movie_matcher.dart';
import '../support/wait.dart';

const movie = ContentItem(
    id: 'tmdb:movie:157336',
    isTv: false,
    title: '星际穿越',
    originalTitle: 'Interstellar',
    overview: '',
    date: '2014-11-12',
    providerIds: {'tmdb': '157336'});
void main() {
  test('verified header streams before blocked upstream and never duplicates media bytes', () async {
    final gate=Completer<void>();
    final server=await HttpServer.bind(InternetAddress.loopbackIPv4,0);
    final data=Uint8List.fromList(List.generate(PlaybackSession.chunkSize*3,(i)=>i%251));
    server.listen((request) async {
      final range=ByteRange.parse(request.headers.value('range'),data.length);
      if(range.start==0)await gate.future;
      request.response.statusCode=206;
      request.response.headers.set('Content-Range','bytes ${range.start}-${range.end}/${data.length}');
      request.response.contentLength=range.length;
      request.response.add(Uint8List.sublistView(data,range.start,range.end+1));
      await request.response.close();
    });
    final root=await Directory.systemTemp.createTemp('verified-prefix-');
    final proxy=LocalRangeProxy(root),client=HttpClient();
    late ResolvedMedia media;
    media=ResolvedMedia(file:ShareFile(share:const ShareCandidate(shareId:'prefix',name:'film'),id:'file',parentId:'0',name:'film.mkv',size:data.length),
      upstream:Uri.parse('http://127.0.0.1:${server.port}'),headers:const{},refresh:(_)async=>media)
      ..verifiedPrefix=Uint8List.fromList(data.take(4096).toList());
    try {
      final local=await proxy.open(media,workers:8,cacheBytes:256*1024*1024);
      final request=await client.getUrl(local);
      final response=await request.close().timeout(const Duration(seconds:2));
      final chunks=StreamIterator<List<int>>(response);
      expect(await chunks.moveNext().timeout(const Duration(seconds:2)),true);
      final result=BytesBuilder()..add(chunks.current);
      expect(result.length,4096);
      expect(gate.isCompleted,false);
      final tail=await client.getUrl(local);
      tail.headers.set('Range','bytes=${data.length-100}-');
      final tailResponse=await tail.close().timeout(const Duration(seconds:2));
      final tailBytes=await tailResponse.fold<List<int>>([], (all,b)=>all..addAll(b));
      expect(tailBytes,data.sublist(data.length-100));
      gate.complete();
      while(await chunks.moveNext())result.add(chunks.current);
      expect(result.takeBytes(),data);
    } finally {
      if(!gate.isCompleted)gate.complete();
      client.close(force:true);await disposeProxy(proxy);await server.close(force:true);await deleteWhenReleased(root);
    }
  });
  test('player completion without position marks only captured profile/movie and stable resource', () async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final store = MovieWatchStateStore(prefs);
    await store.mark('dad', movie, true, resourceId: 'quark:share:file');
    expect(store.isWatched('dad', movie), true);
    expect(store.isWatched('mom', movie), false);
    expect(store.continuing('dad'), isEmpty);
    final restored = MovieWatchStateStore(prefs);
    expect(restored.get('dad', '157336')!.lastResourceId, 'quark:share:file');
    expect(restored.get('dad', '157336')!.durationMs, 0);
  });
  test('first playback bytes stream before a later Range worker completes',
      () async {
    final gate = Completer<void>();
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final total = PlaybackSession.chunkSize * 3;
    server.listen((req) async {
      final range = ByteRange.parse(req.headers.value('range'), total);
      if (range.start == PlaybackSession.chunkSize) await gate.future;
      req.response.statusCode = 206;
      req.response.headers
          .set('Content-Range', 'bytes ${range.start}-${range.end}/$total');
      req.response.contentLength = range.length;
      req.response.add(Uint8List(range.length)..fillRange(0, range.length, 7));
      await req.response.close();
    });
    final root = await Directory.systemTemp.createTemp('first-block-');
    final proxy = LocalRangeProxy(root), client = HttpClient();
    const share = ShareCandidate(shareId: 'test', name: 'test');
    late ResolvedMedia media;
    media = ResolvedMedia(
        file: ShareFile(
            share: share,
            id: 'file',
            parentId: '0',
            name: 'film.mkv',
            size: total),
        upstream: Uri.parse('http://127.0.0.1:${server.port}'),
        headers: const {},
        refresh: (_) async => media);
    try {
      final local =
          await proxy.open(media, workers: 8, cacheBytes: 256 * 1024 * 1024);
      final request = await client.getUrl(local);
      request.headers
          .set('Range', 'bytes=0-${PlaybackSession.chunkSize * 2 - 1}');
      final response =
          await request.close().timeout(const Duration(seconds: 2));
      final chunks = StreamIterator<List<int>>(response);
      expect(await chunks.moveNext().timeout(const Duration(seconds: 2)), true);
      expect(gate.isCompleted, false);
      expect(chunks.current.first, 7);
      var bytes = chunks.current.length;
      gate.complete();
      while (await chunks.moveNext()) {
        bytes += chunks.current.length;
      }
      expect(bytes, PlaybackSession.chunkSize * 2);
    } finally {
      if (!gate.isCompleted) gate.complete();
      client.close(force: true);
      await disposeProxy(proxy);
      await server.close(force: true);
      await deleteWhenReleased(root);
    }
  });
  test(
      'shared prefetch block survives speculative cancellation for tail reader',
      () async {
    final gate = Completer<void>(), entered = Completer<void>();
    var downloads = 0;
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final total = PlaybackSession.chunkSize * 3;
    server.listen((req) async {
      final range = ByteRange.parse(req.headers.value('range'), total);
      if (range.start == PlaybackSession.chunkSize) {
        downloads++;
        if (!entered.isCompleted) entered.complete();
        await gate.future;
      }
      req.response.statusCode = 206;
      req.response.headers
          .set('Content-Range', 'bytes ${range.start}-${range.end}/$total');
      req.response.contentLength = range.length;
      req.response.add(Uint8List(range.length)..fillRange(0, range.length, 7));
      await req.response.close();
    });
    final root = await Directory.systemTemp.createTemp('first-block-');
    final proxy = LocalRangeProxy(root), client = HttpClient();
    const share = ShareCandidate(shareId: 'test', name: 'test');
    late ResolvedMedia media;
    media = ResolvedMedia(
        file: ShareFile(
            share: share,
            id: 'file',
            parentId: '0',
            name: 'film.mkv',
            size: total),
        upstream: Uri.parse('http://127.0.0.1:${server.port}'),
        headers: const {},
        refresh: (_) async => media);
    try {
      final local =
          await proxy.open(media, workers: 8, cacheBytes: 256 * 1024 * 1024);
      proxy.current!.prefetchFrom(PlaybackSession.chunkSize);
      await entered.future.timeout(const Duration(seconds: 2));
      final request = await client.getUrl(local);
      request.headers.set('Range',
          'bytes=${PlaybackSession.chunkSize}-${PlaybackSession.chunkSize * 2 - 1}');
      final responseFuture = request.close();
      await Future<void>.delayed(const Duration(milliseconds: 100));
      proxy.current!.seek(0);
      gate.complete();
      final response = await responseFuture.timeout(const Duration(seconds: 2));
      final bytes = await response.fold<int>(0, (n, data) => n + data.length);
      expect(bytes, PlaybackSession.chunkSize);
      expect(downloads, 1);
      expect(proxy.current!.closed, false);
    } finally {
      if (!gate.isCompleted) gate.complete();
      client.close(force: true);
      await disposeProxy(proxy);
      await server.close(force: true);
      await deleteWhenReleased(root);
    }
  });
  test('a distant seek releases two abandoned ranges without closing session',
      () async {
    final gate = Completer<void>(), entered = Completer<void>();
    var waiting = 0;
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final total = PlaybackSession.chunkSize * 64;
    server.listen((req) async {
      final range = ByteRange.parse(req.headers.value('range'), total);
      if (range.start < PlaybackSession.chunkSize * 2) {
        waiting++;
        if (waiting == 2) entered.complete();
        await gate.future;
      }
      req.response.statusCode = 206;
      req.response.headers
          .set('Content-Range', 'bytes ${range.start}-${range.end}/$total');
      req.response.contentLength = range.length;
      req.response.add(Uint8List(range.length)..fillRange(0, range.length, 7));
      try {
        await req.response.close();
      } catch (_) {}
    });
    final root = await Directory.systemTemp.createTemp('first-block-');
    final proxy = LocalRangeProxy(root), client = HttpClient();
    const share = ShareCandidate(shareId: 'test', name: 'test');
    late ResolvedMedia media;
    media = ResolvedMedia(
        file: ShareFile(
            share: share,
            id: 'file',
            parentId: '0',
            name: 'film.mkv',
            size: total),
        upstream: Uri.parse('http://127.0.0.1:${server.port}'),
        headers: const {},
        refresh: (_) async => media);
    try {
      final local =
          await proxy.open(media, workers: 8, cacheBytes: 256 * 1024 * 1024);
      Future<void> abandoned(int offset) async {
        final request = await client.getUrl(local);
        request.headers.set(
            'Range', 'bytes=$offset-${offset + PlaybackSession.chunkSize - 1}');
        try {
          await (await request.close()).drain<void>();
        } catch (_) {}
      }

      final oldA = abandoned(0), oldB = abandoned(PlaybackSession.chunkSize);
      await entered.future.timeout(const Duration(seconds: 2));
      final request = await client.getUrl(local);
      final offset = PlaybackSession.chunkSize * 32;
      request.headers.set('Range', 'bytes=$offset-${offset + 99}');
      final response =
          await request.close().timeout(const Duration(seconds: 2));
      final bytes = await response.fold<int>(0, (n, data) => n + data.length);
      expect(bytes, 100);
      expect(proxy.current!.closed, false);
      await Future.wait([oldA, oldB]).timeout(const Duration(seconds: 2));
    } finally {
      if (!gate.isCompleted) gate.complete();
      client.close(force: true);
      await disposeProxy(proxy);
      await server.close(force: true);
      await deleteWhenReleased(root);
    }
  });
  test('a transient disconnected Range retries the same selected resource',
      () async {
    final gate = Completer<void>();
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final total = PlaybackSession.chunkSize * 3;
    var first = true;
    server.listen((req) async {
      final range = ByteRange.parse(req.headers.value('range'), total);
      if (range.start == 0 && first) {
        first = false;
        final socket = await req.response.detachSocket(writeHeaders: false);
        socket.destroy();
        return;
      }
      req.response.statusCode = 206;
      req.response.headers
          .set('Content-Range', 'bytes ${range.start}-${range.end}/$total');
      req.response.contentLength = range.length;
      req.response.add(Uint8List(range.length)..fillRange(0, range.length, 7));
      await req.response.close();
    });
    final root = await Directory.systemTemp.createTemp('first-block-');
    final proxy = LocalRangeProxy(root), client = HttpClient();
    const share = ShareCandidate(shareId: 'test', name: 'test');
    late ResolvedMedia media;
    media = ResolvedMedia(
        file: ShareFile(
            share: share,
            id: 'file',
            parentId: '0',
            name: 'film.mkv',
            size: total),
        upstream: Uri.parse('http://127.0.0.1:${server.port}'),
        headers: const {},
        refresh: (_) async => media);
    try {
      final local =
          await proxy.open(media, workers: 8, cacheBytes: 256 * 1024 * 1024);
      final request = await client.getUrl(local);
      request.headers
          .set('Range', 'bytes=0-${PlaybackSession.chunkSize * 2 - 1}');
      final response =
          await request.close().timeout(const Duration(seconds: 2));
      final chunks = StreamIterator<List<int>>(response);
      expect(await chunks.moveNext().timeout(const Duration(seconds: 2)), true);
      expect(gate.isCompleted, false);
      expect(chunks.current.first, 7);
      var bytes = chunks.current.length;
      gate.complete();
      while (await chunks.moveNext()) {
        bytes += chunks.current.length;
      }
      expect(bytes, PlaybackSession.chunkSize * 2);
      expect(proxy.current!.resourceId, media.file.identity.id);
      expect(proxy.current!.diagnostics['transportRetries'], greaterThan(0));
    } finally {
      if (!gate.isCompleted) gate.complete();
      client.close(force: true);
      await disposeProxy(proxy);
      await server.close(force: true);
      await deleteWhenReleased(root);
    }
  });
  test('closing a streaming session releases blocked workers after headers',
      () async {
    final gate = Completer<void>();
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final total = PlaybackSession.chunkSize * 3;
    server.listen((req) async {
      final range = ByteRange.parse(req.headers.value('range'), total);
      if (range.start == PlaybackSession.chunkSize) await gate.future;
      req.response.statusCode = 206;
      req.response.headers
          .set('Content-Range', 'bytes ${range.start}-${range.end}/$total');
      req.response.contentLength = range.length;
      req.response.add(Uint8List(range.length)..fillRange(0, range.length, 7));
      await req.response.close();
    });
    final root = await Directory.systemTemp.createTemp('first-block-');
    final proxy = LocalRangeProxy(root), client = HttpClient();
    const share = ShareCandidate(shareId: 'test', name: 'test');
    late ResolvedMedia media;
    media = ResolvedMedia(
        file: ShareFile(
            share: share,
            id: 'file',
            parentId: '0',
            name: 'film.mkv',
            size: total),
        upstream: Uri.parse('http://127.0.0.1:${server.port}'),
        headers: const {},
        refresh: (_) async => media);
    try {
      final local =
          await proxy.open(media, workers: 8, cacheBytes: 256 * 1024 * 1024);
      final request = await client.getUrl(local);
      request.headers
          .set('Range', 'bytes=0-${PlaybackSession.chunkSize * 2 - 1}');
      final response =
          await request.close().timeout(const Duration(seconds: 2));
      final chunks = StreamIterator<List<int>>(response);
      expect(await chunks.moveNext().timeout(const Duration(seconds: 2)), true);
      expect(gate.isCompleted, false);
      expect(chunks.current.first, 7);
      final session = proxy.current!;
      await proxy.closePlayback(session.id).timeout(const Duration(seconds: 2));
      expect(session.closed, true);
      expect(await session.directory.exists(), false);
      try {
        while (await chunks.moveNext()) {}
      } catch (_) {}
    } finally {
      if (!gate.isCompleted) gate.complete();
      client.close(force: true);
      await disposeProxy(proxy);
      await server.close(force: true);
      await deleteWhenReleased(root);
    }
  });
  test(
      'resource identity survives signed URL rotation and preserves file identity',
      () {
    expect(ResourceIdentity('abc', 'file/1').id, 'quark:abc:file%2F1');
    expect(
        () =>
            ResourceIdentity.shareIdFrom(Uri.parse('https://evil.test/s/abc')),
        throwsFormatException);
  });
  test('PanSou deduplicates representations without dropping extraction code',
      () {
    final results = PanSouClient.parseSearch({
      'results': [
        {
          'title': 'movie',
          'links': [
            {'type': 'quark', 'url': 'https://pan.quark.cn/s/abc'}
          ]
        }
      ],
      'merged_by_type': {
        'quark': [
          {'url': 'https://pan.quark.cn/s/abc', 'password': '1234'}
        ]
      }
    });
    expect(results.length, 1);
    expect(results.single.password, '1234');
  });
  test('timeout closes network operation instead of waiting forever', () async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((req) {});
    try {
      await expectLater(
          JsonTransport(timeout: const Duration(milliseconds: 80))
              .request(Uri.parse('http://127.0.0.1:${server.port}')),
          throwsA(isA<PlaybackFailure>()));
    } finally {
      await server.close(force: true);
    }
  });
  test('official movie matching rejects wrong years, previews and CAM', () {
    expect(MovieMatcher.matches(movie, 'Interstellar.2014.2160p.mkv'), true);
    expect(MovieMatcher.matches(movie, 'Interstellar.2025.2160p.mkv'), false);
    expect(MovieMatcher.matches(movie, '星际穿越 2014 预告.mp4'), false);
    expect(MovieMatcher.matches(movie, 'Interstellar.2014.CAM.mkv'), false);
  });
  test('six calendar months clamp month-end rather than assuming 180 days', () {
    expect(addCalendarMonths(DateTime(2026, 8, 31), 6), DateTime(2027, 2, 28));
    final c = ReleaseCandidate(movie, DateTime(2026, 4, 5),
        state: Availability.available);
    expect(c.expired(DateTime(2026, 10, 5)), false);
    expect(c.expired(DateTime(2026, 10, 5, 23, 59)), false);
    expect(c.expired(DateTime(2026, 10, 6)), true);
    expect(c.due(DateTime(2026, 9, 1)), true); // Verified rows without a check timestamp need revalidation.
  });
  test('movie progress boundaries, resource replacement and profile ownership',
      () async {
    SharedPreferences.setMockInitialValues({});
    final store = MovieWatchStateStore(await SharedPreferences.getInstance());
    Future<void> record(int position, String resource) => store.record(
        profileId: 'dad',
        item: movie,
        positionMs: position,
        durationMs: 1000000,
        resourceId: resource);
    await record(299999, 'share1');
    expect(store.continuing('dad'), isEmpty);
    expect(store.get('dad', '157336')!.resumeMs, 0);
    await record(300000, 'share1');
    expect(store.continuing('dad').single.resumeMs, 270000);
    await record(949999, 'share2');
    expect(store.get('dad', '157336')!.lastResourceId, 'share2');
    expect(store.continuing('mom'), isEmpty);
    await record(950000, 'share2');
    expect(store.continuing('dad'), isEmpty);
    expect(store.isWatched('dad', movie), true);
    await record(400000, 'share3');
    expect(store.isWatched('dad', movie), true);
    await store.mark('dad', movie, false);
    expect(store.isWatched('dad', movie), false);
    final restored =
        MovieWatchStateStore(await SharedPreferences.getInstance());
    expect(restored.get('dad', '157336')!.lastResourceId, 'share3');
  });
  test('Range handles suffix, open end, cropping and invalid/multi range', () {
    expect(ByteRange.parse('bytes=-100', 1000).start, 900);
    expect(ByteRange.parse('bytes=800-', 1000).length, 200);
    expect(ByteRange.parse('bytes=800-2000', 1000).end, 999);
    expect(() => ByteRange.parse('bytes=1000-', 1000),
        throwsA(isA<PlaybackFailure>()));
    expect(() => ByteRange.parse('bytes=0-1,4-5', 1000),
        throwsA(isA<PlaybackFailure>()));
  });
  test(
      'Proxy reorders real upstream chunks and supports independent tail/seek without killing session',
      () async {
    final data = Uint8List.fromList(
        List.generate(PlaybackSession.chunkSize * 3 + 73, (i) => i % 251));
    final upstream = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    var calls = 0;
    upstream.listen((req) async {
      calls++;
      final range = ByteRange.parse(req.headers.value('range'), data.length);
      if (range.start == 0)
        await Future<void>.delayed(const Duration(milliseconds: 40));
      req.response.statusCode = 206;
      req.response.headers.set(
          'Content-Range', 'bytes ${range.start}-${range.end}/${data.length}');
      req.response.contentLength = range.length;
      req.response.add(Uint8List.sublistView(data, range.start, range.end + 1));
      await req.response.close();
    });
    final root = await Directory.systemTemp.createTemp('ltv-proxy-test-');
    const share = ShareCandidate(shareId: 'test', name: 'test');
    final file = ShareFile(
        share: share,
        id: '1',
        parentId: '0',
        name: 'movie.mkv',
        size: data.length);
    late ResolvedMedia media;
    media = ResolvedMedia(
        file: file,
        upstream: Uri.parse('http://127.0.0.1:${upstream.port}/file'),
        headers: {},
        refresh: (_) async => media);
    final proxy = LocalRangeProxy(root), client = HttpClient();
    try {
      final uri = await proxy.open(media);
      Future<List<int>> fetch(String range) async {
        final req = await client.getUrl(uri);
        req.headers.set('Range', range);
        final res = await req.close();
        expect(res.statusCode, 206);
        return res
            .fold<List<int>>([], (buffer, chunk) => buffer..addAll(chunk));
      }

      expect(await fetch('bytes=11-${data.length - 2}'),
          data.sublist(11, data.length - 1));
      final firstCalls = calls;
      expect(await fetch('bytes=-73'), data.sublist(data.length - 73));
      expect(calls, firstCalls);
      final session = proxy.current!;
      session.seek(700000);
      expect(session.closed, false);
      expect(await fetch('bytes=700000-700333'), data.sublist(700000, 700334));
      final head = await client.openUrl('HEAD', uri);
      final res = await head.close();
      expect(res.statusCode, 200);
      expect(res.contentLength, data.length);
      await res.drain<void>();
      await proxy.closePlayback(session.id);
      await proxy.closePlayback(session.id);
      expect(session.closed, true);
      expect(await session.directory.exists(), false);
    } finally {
      client.close(force: true);
      await disposeProxy(proxy);
      await upstream.close(force: true);
      await deleteWhenReleased(root);
    }
  });
  test('upstream ignoring Range cannot poison the playback cache', () async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((req) async {
      req.response.write('bad');
      await req.response.close();
    });
    final dir = await Directory.systemTemp.createTemp('ltv-invalid-range-');
    final file = ShareFile(
        share: const ShareCandidate(shareId: 'x', name: 'x'),
        id: 'f',
        parentId: '0',
        name: 'movie.mkv',
        size: 3);
    late ResolvedMedia media;
    media = ResolvedMedia(
        file: file,
        upstream: Uri.parse('http://127.0.0.1:${server.port}'),
        headers: {},
        refresh: (_) async => media);
    final proxy = LocalRangeProxy(dir), client = HttpClient();
    try {
      final uri = await proxy.open(media);
      final req = await client.getUrl(uri);
      req.headers.set('Range', 'bytes=0-2');
      await expectLater(
          req.close().then((res) => res.drain<void>()), throwsA(anything));
      expect((await proxy.current!.directory.list().toList()).whereType<File>(),
          isEmpty);
    } finally {
      client.close(force: true);
      await disposeProxy(proxy);
      await server.close(force: true);
      await deleteWhenReleased(dir);
    }
  });
}
