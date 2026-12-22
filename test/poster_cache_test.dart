import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:transparent_image/transparent_image.dart';
import 'package:flauncher/providers/poster_cache.dart';
import 'support/wait.dart';

void main() {
  test(
      'failed image automatically retries; coalesced requests and disk cache remain valid',
      () async {
    final folder = await Directory.systemTemp.createTemp('launcher-artwork-');
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    var calls = 0;
    server.listen((request) async {
      calls++;
      if (calls == 1) {
        request.response.statusCode = 503;
      } else {
        request.response.add(kTransparentImage);
      }
      await request.response.close();
    });
    final uri = Uri.http('127.0.0.1:${server.port}', '/t/p/w500/a.png');
    final cache =
        PosterCache(directory: () async => folder, allowedHosts: {'127.0.0.1'});
    try {
      final data = await Future.wait([cache.load(uri), cache.load(uri)]);
      expect(data.first, kTransparentImage);
      expect(calls, 2);
      expect(await cache.load(uri), kTransparentImage);
      expect(calls, 2);
      final restarted = PosterCache(
          directory: () async => folder, allowedHosts: {'127.0.0.1'});
      try {
        expect(await restarted.load(uri), kTransparentImage);
        expect(calls, 2);
      } finally {
        restarted.close();
      }
    } finally {
      cache.close();
      await server.close(force: true);
      await deleteWhenReleased(folder);
    }
  });
  test('corrupt cache is repaired and unavailable disk does not block images',
      () async {
    final folder = await Directory.systemTemp.createTemp('launcher-artwork-');
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((request) async {
      request.response.add(kTransparentImage);
      await request.response.close();
    });
    final uri = Uri.http('127.0.0.1:${server.port}', '/t/p/w500/a.png');
    final cache =
        PosterCache(directory: () async => folder, allowedHosts: {'127.0.0.1'});
    final brokenDisk = PosterCache(
        directory: () async => throw FileSystemException('full'),
        allowedHosts: {'127.0.0.1'});
    try {
      expect(await cache.load(uri), kTransparentImage);
      final saved =
          (await folder.list().where((entry) => entry is File).toList()).single
              as File;
      await saved.writeAsString('<html>failure</html>');
      final restarted = PosterCache(
          directory: () async => folder, allowedHosts: {'127.0.0.1'});
      try {
        expect(await restarted.load(uri), kTransparentImage);
        expect(await saved.readAsBytes(), kTransparentImage);
      } finally {
        restarted.close();
      }
      expect(await brokenDisk.load(uri), kTransparentImage);
    } finally {
      cache.close();
      brokenDisk.close();
      await server.close(force: true);
      await deleteWhenReleased(folder);
    }
  });
  test(
      'image downloads are bounded to three and HTML is never cached as artwork',
      () async {
    final folder = await Directory.systemTemp.createTemp('launcher-artwork-');
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    var active = 0;
    var peak = 0;
    server.listen((request) async {
      active++;
      if (active > peak) peak = active;
      await Future<void>.delayed(const Duration(milliseconds: 20));
      request.response.add(kTransparentImage);
      await request.response.close();
      active--;
    });
    final cache =
        PosterCache(directory: () async => folder, allowedHosts: {'127.0.0.1'});
    try {
      await Future.wait(List.generate(
          12,
          (index) => cache.load(
              Uri.http('127.0.0.1:${server.port}', '/t/p/w500/$index.png'))));
      expect(peak, lessThanOrEqualTo(3));
      expect(PosterCache.isImage(kTransparentImage), isTrue);
      final files = await folder
          .list()
          .where((entry) => entry is File)
          .cast<File>()
          .toList();
      expect(files.length, 12);
      for (final file in files) {
        expect(PosterCache.isImage(await file.readAsBytes()), isTrue);
      }
    } finally {
      cache.close();
      await server.close(force: true);
      await deleteWhenReleased(folder);
    }
  });

  test('disk cache keeps up to its limit and drops the oldest posters first',
      () async {
    final folder = await Directory.systemTemp.createTemp('launcher-artwork-');
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((request) async {
      request.response.add(kTransparentImage);
      await request.response.close();
    });
    final old = DateTime.now().subtract(const Duration(days: 30));
    for (var i = 0; i < 8; i++) {
      final file = File('${folder.path}/old_$i.png');
      await file.writeAsBytes(kTransparentImage);
      await file.setLastModified(old.add(Duration(minutes: i)));
    }
    final cache = PosterCache(
        directory: () async => folder,
        allowedHosts: {'127.0.0.1'},
        maxFiles: 5);
    try {
      await cache.load(Uri.http('127.0.0.1:${server.port}', '/t/p/w500/new.png'));
      await Future<void>.delayed(const Duration(milliseconds: 300));
      final names = (await folder.list().where((e) => e is File).toList())
          .map((e) => e.path.split(Platform.pathSeparator).last)
          .toSet();
      expect(names.length, 5);
      expect(names.any((n) => n.endsWith('new.png')), isTrue);
      expect(names.contains('old_0.png'), isFalse);
      expect(names.contains('old_7.png'), isTrue);
    } finally {
      cache.close();
      await server.close(force: true);
      await deleteWhenReleased(folder);
    }
  });
}
