import 'dart:convert';
import 'dart:io';
import 'package:path_provider/path_provider.dart';
import 'pansou.dart';
import 'resource.dart';
import 'search_trace.dart';

/// Where the relay address, token and on/off switch are kept on this device.
/// A private file, not the preferences: backups export every preference.
class QuarkRelayStorage {
  const QuarkRelayStorage();
  Future<File> _file() async =>
      File('${(await getApplicationSupportDirectory()).path}/quark-relay.json');
  Future<Map<String, dynamic>?> read() async {
    final file = await _file();
    return await file.exists()
        ? jsonDecode(await file.readAsString()) as Map<String, dynamic>
        : null;
  }

  Future<void> write(Map<String, dynamic> value) async {
    final file = await _file(), staging = File('${file.path}.tmp');
    await staging.writeAsString(jsonEncode(value), flush: true);
    await staging.rename(file.path);
  }
}

/// Optional Cloudflare Worker of the user's own that forwards anonymous Quark
/// share reads (`share/sharepage/token` and `share/sharepage/detail`). Far
/// from China it answers in about half the time of a direct call. It never
/// sees the account cookie. When it is off, not configured or failing, share
/// reads go straight to Quark.
class QuarkRelay {
  static const _buildHost = String.fromEnvironment('QUARK_RELAY_HOST');
  static const _buildToken = String.fromEnvironment('QUARK_RELAY_TOKEN');
  static const _prefix = '/q/1/clouddrive/';
  static const shareReads = {'share/sharepage/token', 'share/sharepage/detail'};
  static const cooldown = Duration(minutes: 3);

  final QuarkRelayStorage storage;
  final DateTime Function() _now;
  String _host, _token;
  bool _enabled = true;
  DateTime? _downUntil;
  QuarkRelay({String? host, String? token, DateTime Function()? now,
      this.storage = const QuarkRelayStorage()})
      : _host = host ?? _buildHost,
        _token = token ?? _buildToken,
        _now = now ?? DateTime.now;

  String get host => _host;
  String get token => _token;
  bool get enabled => _enabled;
  bool get configured => _host.isNotEmpty && _token.isNotEmpty;
  bool get available {
    final until = _downUntil;
    return configured && _enabled && (until == null || !_now().isBefore(until));
  }

  /// The values saved on this device. A build that carries its own values
  /// saves them once, so a later build without them keeps working.
  Future<void> load() async {
    try {
      final saved = await storage.read();
      if (saved == null) {
        if (configured) await _save();
        return;
      }
      _host = parseHost('${saved['host'] ?? ''}') ?? '';
      _token = '${saved['token'] ?? ''}';
      _enabled = saved['enabled'] != false;
    } catch (_) {
      searchTrace('quarkRelay', {'event': 'load_failed'});
    }
  }

  Future<void> _save() =>
      storage.write({'host': _host, 'token': _token, 'enabled': _enabled});

  /// Saves an address and token that [verify] accepted, and turns the relay on.
  Future<void> configure(String host, String token) =>
      _change(host, token, true);
  Future<void> setEnabled(bool value) => _change(_host, _token, value);
  Future<void> clear() => _change('', '', true);
  Future<void> _change(String host, String token, bool enabled) async {
    final oldHost = _host, oldToken = _token, oldEnabled = _enabled;
    _host = host;
    _token = token;
    _enabled = enabled;
    _downUntil = null;
    try {
      await _save();
    } catch (_) {
      _host = oldHost;
      _token = oldToken;
      _enabled = oldEnabled;
      rethrow;
    }
  }

  /// The host of a pasted Worker address, or null when it is not a plain
  /// https address.
  static String? parseHost(String input) {
    final text = input.trim();
    if (text.isEmpty || text.contains(RegExp(r'\s'))) return null;
    final uri = Uri.tryParse(text.contains('://') ? text : 'https://$text');
    if (uri == null || uri.scheme != 'https' || uri.userInfo.isNotEmpty ||
        uri.hasPort && uri.port != 443 || uri.hasQuery || uri.hasFragment ||
        uri.path.isNotEmpty && uri.path != '/' ||
        !RegExp(r'^[A-Za-z0-9-]+(\.[A-Za-z0-9-]+)+$').hasMatch(uri.host)) return null;
    return uri.host;
  }

  /// One anonymous read of a share that does not exist. Quark's own "no such
  /// share" proves the address and the token work; anything else throws.
  static Future<void> verify(JsonTransport transport, String host, String token) async {
    try {
      final answer = await transport.request(
          Uri.https(host, '${_prefix}share/sharepage/token', {'pr': 'ucpro', 'fr': 'pc'}),
          body: {'pwd_id': '000000000000', 'passcode': ''},
          headers: {'x-relay-token': token, 'Referer': 'https://pan.quark.cn/',
            'Origin': 'https://pan.quark.cn'});
      if (answer['code'] is! int) throw const PlaybackFailure('RELAY_FAILED');
    } on PlaybackFailure catch (e) {
      if (!const ['SHARE_NOT_FOUND', 'LINK_BAD', 'QUARK_REFUSED'].contains(e.kind)) rethrow;
    }
  }

  Uri uri(String path, Map<String, String> params) =>
      Uri.https(_host, '$_prefix$path', params);

  /// A relay fault (not a Quark answer): use Quark directly for a while.
  void markDown(String reason) {
    _downUntil = _now().add(cooldown);
    searchTrace('quarkRelay', {'event': 'down', 'reason': reason});
  }

  /// Whether [uri] goes through a relay. Quark itself has no such path.
  static bool isRelay(Uri uri) => uri.path.startsWith(_prefix);

  /// Same Quark endpoint, reached directly or through the relay.
  static bool isQuarkPath(Uri uri, String path) =>
      (uri.host == 'drive-pc.quark.cn' && uri.path == '/1/clouddrive/$path') ||
      uri.path == '$_prefix$path';
}
