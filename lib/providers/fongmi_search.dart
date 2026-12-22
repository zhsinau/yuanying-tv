import 'dart:async';
import 'dart:convert';
import 'dart:io';
import '../flauncher_channel.dart';
import '../models/content_item.dart';

class FongMiFailure implements Exception {
  final String kind;
  const FongMiFailure(this.kind);
}

class FongMiSearch {
  final FLauncherChannel channel;
  final Future<String> Function(Uri)? request;
  final Future<void> Function(Duration) delay;
  FongMiSearch(
      {FLauncherChannel? channel,
      this.request,
      Future<void> Function(Duration)? delay})
      : channel = channel ?? FLauncherChannel(),
        delay = delay ?? Future<void>.delayed;
  int? _port;
  int? get observationPort => _port;
  Future<int?> findObservationPort() async {
    if (_port != null) {
      try {
        final device =
            jsonDecode(await _get(Uri.http('127.0.0.1:$_port', '/device')));
        if (device is Map &&
            device['uuid'] is String &&
            device['name'] is String &&
            [0, 1].contains(device['type']) &&
            Uri.tryParse('${device['ip'] ?? ''}')?.port == _port) return _port;
      } catch (_) {}
      _port = null;
    }
    return _port = await _probe();
  }


  static String queryFor(ContentItem item) => item.title.trim().isNotEmpty
      ? item.title.trim()
      : item.originalTitle.trim();
  Future<String> _get(Uri uri) async {
    if (request != null) return request!(uri);
    final client = HttpClient()
      ..connectionTimeout = const Duration(milliseconds: 700);
    try {
      final req =
          await client.getUrl(uri).timeout(const Duration(milliseconds: 900));
      final response =
          await req.close().timeout(const Duration(milliseconds: 900));
      if (response.statusCode != 200) throw const FongMiFailure('server');
      return await utf8.decoder
          .bind(response)
          .join()
          .timeout(const Duration(seconds: 2));
    } finally {
      client.close(force: true);
    }
  }

  Future<int?> _probe() async {
    for (var base = 9978; base <= 9998; base += 7) {
      final found = await Future.wait(List.generate(7, (offset) async {
        final port = base + offset;
        if (port > 9998) return null;
        try {
          final data =
              jsonDecode(await _get(Uri.http('127.0.0.1:$port', '/device')));
          // Match the documented device response before issuing any command.
          if (data is Map &&
              data['uuid'] is String &&
              data['name'] is String &&
              (data['type'] == 0 || data['type'] == 1) &&
              data['ip'] is String &&
              Uri.tryParse(data['ip'])?.port == port) return port;
        } catch (_) {}
        return null;
      }));
      for (final port in found) {
        if (port != null) return port;
      }
    }
    return null;
  }

  Future<void> search(ContentItem item) async {
    final word = queryFor(item);
    if (word.isEmpty) throw const FongMiFailure('title');
    final apps = await channel.getApplications();
    final candidates = apps
        .where((app) => (app['packageName'] as String? ?? '')
            .startsWith('com.fongmi.android.tv'))
        .toList();
    if (candidates.isEmpty)
      candidates.addAll(apps.where((app) => app['name'] == '影视'));
    if (candidates.isEmpty) throw const FongMiFailure('not_installed');
    await channel.launchApp(candidates.first['packageName'] as String);
    for (var attempt = 0; attempt < 3; attempt++) {
      if (attempt > 0) await delay(const Duration(milliseconds: 800));
      if (_port != null) {
        try {
          final data =
              jsonDecode(await _get(Uri.http('127.0.0.1:$_port', '/device')));
          if (data is! Map ||
              data['uuid'] is! String ||
              Uri.tryParse(data['ip']?.toString() ?? '')?.port != _port)
            _port = null;
        } catch (_) {
          _port = null;
        }
      }
      _port ??= await _probe();
      if (_port == null) continue;
      try {
        final response = await _get(Uri.http(
            '127.0.0.1:$_port', '/action', {'do': 'search', 'word': word}));
        if (response.trim().toUpperCase() != 'OK')
          throw const FongMiFailure('server');
        return; // API acknowledges dispatch; FongMi owns search/results/playback.
      } catch (_) {
        _port = null;
      }
    }
    throw const FongMiFailure('unavailable');
  }
}
