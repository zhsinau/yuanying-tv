import 'dart:async';
import 'package:shared_preferences/shared_preferences.dart';
import 'pansou.dart';
import 'resource.dart';

/// The PanSou servers the user entered: their own, or ones that other people
/// run in public. Each one is a separate search source. Only search text is
/// sent to them.
class PanSouServers {
  /// One address, or several separated by spaces.
  static const preferenceKey = 'search.selfPanSou.address';
  static const _build = String.fromEnvironment('PANSOU_ADDRESSES');
  static const limit = 8;
  SharedPreferences? _prefs;
  List<Uri> _addresses = const [];

  /// Scheme, host and port of every server, in the order they were added.
  List<Uri> get addresses => _addresses;
  bool get configured => _addresses.isNotEmpty;

  static String idOf(Uri address) => 'pansou:${address.authority}';
  Uri? address(String id) =>
      _addresses.where((a) => idOf(a) == id).firstOrNull;

  /// The addresses saved on this device. A build that carries some saves them
  /// once, so a later build without them keeps working. Cleared stays cleared.
  void load(SharedPreferences prefs, {String build = _build}) {
    _prefs = prefs;
    final saved = prefs.getString(preferenceKey);
    _addresses = _unique((saved ?? build).split(' ').map(parse).nonNulls);
    if (saved == null && configured) {
      prefs.setString(preferenceKey, _addresses.join(' '));
    }
  }

  Future<void> configure(Iterable<Uri> addresses) async {
    final next = _unique(addresses);
    if (await _prefs?.setString(preferenceKey, next.join(' ')) == false) {
      throw const PlaybackFailure('STORAGE_FAILED');
    }
    _addresses = next;
  }

  Future<void> add(Iterable<Uri> addresses) =>
      configure([..._addresses, ...addresses]);
  Future<void> remove(Uri address) =>
      configure(_addresses.where((a) => a != address));

  /// One entry per host and port, which is what makes the source id.
  static List<Uri> _unique(Iterable<Uri> input) {
    final seen = <String>{};
    return List.unmodifiable(input.where((a) => seen.add(idOf(a))).take(limit));
  }

  /// Everything a user pasted, or null when any part is not a server address.
  static List<Uri>? parseAll(String input) {
    final parts =
        input.split(RegExp(r'[\s,，、;；]+')).where((p) => p.isNotEmpty).toList();
    final found = parts.map(parse).nonNulls.toList();
    return found.isEmpty || found.length != parts.length ? null : found;
  }

  /// A plain http(s) server address. Without a scheme it is http, which is
  /// how PanSou is served by default.
  static Uri? parse(String input) {
    final text = input.trim();
    if (text.isEmpty || text.contains(RegExp(r'\s'))) return null;
    final uri = Uri.tryParse(text.contains('://') ? text : 'http://$text');
    if (uri == null || !const ['http', 'https'].contains(uri.scheme) ||
        uri.userInfo.isNotEmpty || uri.hasQuery || uri.hasFragment ||
        uri.path.isNotEmpty && uri.path != '/' ||
        uri.port < 1 || uri.port > 65535 ||
        !RegExp(r'^[A-Za-z0-9-]+(\.[A-Za-z0-9-]+)*$').hasMatch(uri.host)) return null;
    return Uri(scheme: uri.scheme, host: uri.host, port: uri.hasPort ? uri.port : null);
  }

  /// One real search; throws unless a PanSou answers it.
  static Future<void> verify(JsonTransport transport, Uri address) =>
      PanSouApi.search(transport, address, '流浪地球');
}

class PanSouLink {
  final String title, url, password;
  const PanSouLink(this.title, this.url, this.password);
}

/// PanSou's `/api/search`.
class PanSouApi {
  static const _headers = {'User-Agent': 'Mozilla/5.0'};
  /// An empty first answer is only asked for again while it was a quick one.
  static const quick = Duration(seconds: 3);

  /// Public servers often refuse one request and answer the next, and an
  /// empty first answer can mean the server is still collecting. So a failed
  /// or a quickly empty search is repeated once, as GET, which PanSou accepts
  /// as well. A server that wants a login or limits requests is left alone.
  static Future<List<PanSouLink>> search(
      JsonTransport transport, Uri server, String keyword,
      {Cancellation? cancellation}) async {
    final clock = Stopwatch()..start();
    try {
      final rows = await _ask(transport, server, keyword, cancellation, post: true);
      if (rows.isNotEmpty || clock.elapsed > quick) return rows;
    } catch (error) {
      cancellation?.check();
      if (error is PlaybackFailure &&
          const {'CANCELLED', 'RATE_LIMITED', 'AUTH_REQUIRED'}.contains(error.kind)) rethrow;
      return _ask(transport, server, keyword, cancellation, post: false);
    }
    try {
      return await _ask(transport, server, keyword, cancellation, post: false);
    } catch (_) {
      // The first answer was valid: nothing found.
      cancellation?.check();
      return const [];
    }
  }

  static Future<List<PanSouLink>> _ask(JsonTransport transport, Uri server,
      String keyword, Cancellation? cancellation, {required bool post}) async {
    final uri = server.replace(path: '/api/search', queryParameters: post
        ? null
        : {'kw': keyword, 'cloud_types': 'quark', 'res': 'merge'});
    return read(await transport.request(uri,
        body: post ? {'kw': keyword, 'cloud_types': ['quark'], 'res': 'merge'} : null,
        headers: _headers,
        cancellation: cancellation));
  }

  /// The merged list by drive type, or, from servers that leave it out, the
  /// links inside each result.
  static List<PanSouLink> read(Map<String, dynamic> answer) {
    final data = answer['data'];
    if ((answer['code'] ?? 0) != 0 || data is! Map) {
      throw const PlaybackFailure('SOURCE_REJECTED');
    }
    final merged = data['merged_by_type'];
    final quark = merged is Map ? merged['quark'] : null;
    if (quark is List && quark.isNotEmpty) {
      return [
        for (final row in quark.whereType<Map>())
          PanSouLink('${row['note'] ?? ''}', '${row['url'] ?? ''}',
              '${row['password'] ?? ''}')
      ];
    }
    final results = data['results'];
    return [
      if (results is List)
        for (final row in results.whereType<Map>())
          if (row['links'] is List)
            for (final link in (row['links'] as List).whereType<Map>())
              if ('${link['disk_type'] ?? link['type'] ?? 'quark'}' == 'quark')
                PanSouLink('${row['title'] ?? row['content'] ?? ''}',
                    '${link['url'] ?? ''}', '${link['password'] ?? ''}')
    ];
  }
}
