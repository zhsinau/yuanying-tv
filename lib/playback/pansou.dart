import 'playback_priority.dart';
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'resource.dart';
import 'search_provider.dart';
import 'search_trace.dart';
import 'quark_relay.dart';

class Cancellation {
  bool cancelled = false;
  final _callbacks = <void Function()>[];
  void check() {
    if (cancelled) throw const PlaybackFailure('CANCELLED');
  }

  void attach(void Function() abort) {
    if (cancelled) {
      abort();
    } else {
      _callbacks.add(abort);
    }
  }

  void detach(void Function() abort) => _callbacks.remove(abort);
  void cancel() {
    if (cancelled) return;
    cancelled = true;
    for (final f in List.of(_callbacks)) {
      try { f(); } catch (e) { searchTrace('cancelCallbackFailure', {'type': e.runtimeType.toString()}); }
    }
    _callbacks.clear();
  }
}

/// Each operation owns its connections. A timeout closes them, including a
/// request still establishing its connection. It never leaves an orphan task.
class JsonTransport {
  final Duration timeout;
  const JsonTransport({this.timeout = const Duration(seconds: 18)});
  Future<Map<String, dynamic>> request(Uri uri,
      {Map<String, dynamic>? body,
      Map<String, String> headers = const {},
      Cancellation? cancellation,
      void Function(List<String>)? cookies}) async {
    final releaseBackground = await PlaybackPriority.shared.admit(cancellation);
    final client = HttpClient()..connectionTimeout = timeout;
    final elapsed = Stopwatch()..start();
    void abort() => client.close(force: true);
    cancellation?.attach(abort);
    final timer = Timer(timeout, abort);
    try {
      cancellation?.check();
      final request = await client.openUrl(body == null ? 'GET' : 'POST', uri);
      request.followRedirects = false;
      headers.forEach(request.headers.set);
      if (body != null) {
        request.headers.contentType = ContentType.json;
        request.write(jsonEncode(body));
      }
      final response = await request.close();
      searchTrace('http', {'host': uri.host, 'path': uri.path,
        'status': response.statusCode, 'elapsedMs': elapsed.elapsedMilliseconds});
      cookies?.call(response.headers['set-cookie'] ?? []);
      if (response.statusCode == 401)
        throw const PlaybackFailure('AUTH_REQUIRED');
      if (response.statusCode != 200 && (uri.host == 'drive-pc.quark.cn' || QuarkRelay.isRelay(uri))) {
        // Preserve public API error codes for diagnosis; never expose the
        // response body, credentials, signed tokens or download addresses.
        try {
          final body = await utf8.decoder.bind(response).join();
          final data = jsonDecode(body);
          searchTrace('quarkHttpFailure', {'path': uri.path, 'status': response.statusCode, 'code': data['code']});
          if (uri.path.endsWith('/share/sharepage/token') &&
              [41011, 41012].contains(data['code'])) {
            throw const PlaybackFailure('LINK_BAD');
          }
        } on PlaybackFailure {
          rethrow;
        } catch (_) {}
      }
      if (response.statusCode == 404)
        throw const PlaybackFailure('UNSUPPORTED_API');
      if (response.statusCode != 200)
        throw const PlaybackFailure('NETWORK_FAILED');
      final bytes = BytesBuilder(copy: false);
      await for (final chunk in response) {
        cancellation?.check();
        bytes.add(chunk);
        if (bytes.length > 8 * 1024 * 1024)
          throw const PlaybackFailure('RESPONSE_TOO_LARGE');
      }
      cancellation?.check();
      return Map<String, dynamic>.from(jsonDecode(utf8.decode(bytes.takeBytes())));
    } on PlaybackFailure {
      rethrow;
    } catch (_) {
      searchTrace('transportFailure', {'host': uri.host, 'path': uri.path,
        'cancelled': cancellation?.cancelled == true, 'elapsedMs': elapsed.elapsedMilliseconds});
      cancellation?.check();
      throw const PlaybackFailure('NETWORK_FAILED');
    } finally {
      releaseBackground();
      timer.cancel();
      cancellation?.detach(abort);
      abort();
    }
  }
}

class PanSouClient implements SearchProvider {
  final Uri? endpoint;
  @override
  final String id;
  final JsonTransport transport;
  const PanSouClient(
      {this.endpoint,
      this.id = 'pansou',
      this.transport = const JsonTransport(timeout: Duration(seconds: 6))});
  @override
  Future<List<SearchResource>> search(SearchQuery query,
      {Cancellation? cancellation}) async {
    searchTrace('providerRequest', {'provider': id, 'keyword': query.keyword,
      'method': 'POST', 'cloudTypes': 'quark', 'res': 'merge', 'src': 'all'});
    if (endpoint == null) throw const PlaybackFailure('PROVIDER_UNCONFIGURED');
    final response = await transport.request(endpoint!.resolve('/api/search'),
        body: {
          'kw': query.keyword.trim(),
          'cloud_types': ['quark'],
          'res': 'merge',
          'src': 'all'
        },
        cancellation: cancellation);
    if (response['code'] != null && response['code'] != 0) {
      throw const PlaybackFailure('SEARCH_SCHEMA_FAILED');
    }
    final data = response['data'] is Map
        ? Map<String, dynamic>.from(response['data'])
        : response;
    if (data['merged_by_type'] is! Map && data['results'] is! List) {
      throw const PlaybackFailure('SEARCH_SCHEMA_FAILED');
    }
    final normalized = parseSearch(data);
    searchTrace('providerResponse', {'provider': id, 'keyword': query.keyword,
      'code': response['code'], 'rawTotal': data['total'],
      'mergedQuark': ((data['merged_by_type'] as Map?)?['quark'] as List?)?.length,
      'normalized': normalized.length});
    return normalized
        .map((s) => SearchResource(
            title: s.name,
            shareUrl: s.uri,
            providerId: id,
            password: s.password,
            datetime: s.sourceTime))
        .toList();
  }

  static List<ShareCandidate> parseSearch(Map<String, dynamic> response) {
    final data = response['data'] is Map
        ? Map<String, dynamic>.from(response['data'])
        : response;
    final found = <String, ShareCandidate>{};
    void add(Map link, Map parent) {
      if (link['type'] != null && link['type'] != 'quark') return;
      try {
        final uri = Uri.parse('${link['url']}');
        final id = ResourceIdentity.shareIdFrom(uri);
        final code =
            '${link['password'] ?? parent['password'] ?? uri.queryParameters['pwd'] ?? uri.queryParameters['passcode'] ?? ''}';
        final candidate = ShareCandidate(
            shareId: id,
            name:
                '${link['title'] ?? parent['title'] ?? link['note'] ?? parent['note'] ?? ''}',
            password: code,
            source: '${parent['source'] ?? link['source'] ?? ''}',
            sourceTime: DateTime.tryParse(
                '${parent['datetime'] ?? parent['time'] ?? ''}'));
        final old = found[id];
        if (old == null || (old.password.isEmpty && code.isNotEmpty))
          found[id] = candidate;
      } catch (_) {}
    }

    for (final result in (data['results'] as List? ?? []).whereType<Map>()) {
      for (final link in (result['links'] as List? ?? []).whereType<Map>())
        add(link, result);
    }
    for (final link
        in ((data['merged_by_type'] as Map?)?['quark'] as List? ?? [])
            .whereType<Map>()) add(link, link);
    return found.values.toList();
  }
}
