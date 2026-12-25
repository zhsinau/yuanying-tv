import 'playback_priority.dart';
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'package:pool/pool.dart';
import 'pansou.dart';
import 'resource.dart';
import 'search_trace.dart';
import 'network_client.dart';
import 'quark_relay.dart';

class SourceRateLimit extends PlaybackFailure {
  final DateTime? retryAt;
  const SourceRateLimit(this.retryAt) : super('RATE_LIMITED');
  static DateTime? parse(String? value, DateTime now) {
    if (value == null) return null;
    final seconds = int.tryParse(value);
    if (seconds != null)
      return now.add(Duration(seconds: seconds < 0 ? 0 : seconds));
    try {
      return HttpDate.parse(value);
    } catch (_) {
      return null;
    }
  }
}

/// A leased client is reusable after a complete response. Cancelling one lease
/// closes that client, never the other requests or the shared pool.
class PooledJsonTransport extends JsonTransport {
  final Pool _pool;
  final HttpClient Function() _createClient;
  final Duration _connectionTimeout;
  final Set<int> _authenticationStatuses;
  final _active=<HttpClient>{};
  final _aborters=<void Function()>{};
  final _idle = <HttpClient>[];
  bool _closed = false;
  final bool fixedLengthJson;
  PooledJsonTransport({Duration timeout=const Duration(seconds:8),int concurrency=3,
      HttpClient Function()? clientFactory,Duration? connectionTimeout,
      this.fixedLengthJson=false,
      Set<int> authenticationStatuses=const{401}})
      : _pool=Pool(concurrency),_createClient=clientFactory??playbackHttpClient,
        _connectionTimeout=connectionTimeout??timeout,
        _authenticationStatuses=authenticationStatuses,super(timeout:timeout);
  Future<String> text(Uri uri,
      {Map<String, dynamic>? body,
      Map<String, String> headers = const {},
      Cancellation? cancellation,
      void Function(List<String>)? cookies}) async {
    final clock = Stopwatch()..start();
    searchTrace('httpRequestQueued', {
      'host': uri.host,
      'path': uri.path,
      'method': body == null ? 'GET' : 'POST'
    });
    cancellation?.check();
    if (_closed) throw const PlaybackFailure('CANCELLED');
    final releaseBackground = await PlaybackPriority.shared.admit(cancellation);
    final queueMs=clock.elapsedMilliseconds;clock.reset();
    searchTrace('httpRequest',{'host':uri.host,'path':uri.path,'queueMs':queueMs,
      'background':PlaybackPriority.shared.background,'playbackProtected':PlaybackPriority.shared.protected});
    final acquisition = _pool.request();
    PoolResource? lease, acquired;
    var abandoned = false;
    final stopped = Completer<void>();
    HttpClient? client;
    var reusable = false, timedOut = false;
    void abort() {
      client?.close(force: true);
      if (!stopped.isCompleted) stopped.complete();
    }
    // A cancelled queued lease still arrives later; return it without opening a socket.
    acquisition.then((value) { acquired=value; if (abandoned) value.release(); });
    _aborters.add(abort);
    cancellation?.attach(abort);
    final timer = Timer(timeout, () {
      timedOut = true;
      abort();
    });
    try {
      lease = await Future.any([acquisition,stopped.future.then<PoolResource>((_) =>
        throw PlaybackFailure(timedOut ? 'TIMEOUT' : 'CANCELLED'))]);
      cancellation?.check();
      if (_closed) throw const PlaybackFailure('CANCELLED');
      client = _idle.isNotEmpty ? _idle.removeLast() : _createClient()
        ..connectionTimeout = _connectionTimeout;
      _active.add(client);
      Future<String> readResponse() async {
      final request = await client!.openUrl(body == null ? 'GET' : 'POST', uri);
      if(stopped.isCompleted){request.abort();throw PlaybackFailure(timedOut?'TIMEOUT':'CANCELLED');}
      request.followRedirects = true;
      request.maxRedirects = 3;
      headers.forEach(request.headers.set);
      if (body != null) {
        request.headers.contentType = ContentType.json;
        if (fixedLengthJson) {
          // Some public APIs reject otherwise identical chunked JSON requests.
          final encoded=utf8.encode(jsonEncode(body));
          request.contentLength=encoded.length;
          request.add(encoded);
        } else {
          request.write(jsonEncode(body));
        }
      }
      final response = await request.close();
      searchTrace('httpResponse', {
        'host': uri.host,
        'path': uri.path,
        'status': response.statusCode,
        'elapsedMs': clock.elapsedMilliseconds
      });
      cookies?.call(response.headers['set-cookie'] ?? []);
      if (response.statusCode != 200) {
        searchTrace('httpFailure', {
          'host': uri.host,
          'path': uri.path,
          'status': response.statusCode
        });
        if (response.statusCode == 429)
          throw SourceRateLimit(SourceRateLimit.parse(
              response.headers.value('retry-after'), DateTime.now()));
        if (response.statusCode == 404 &&
            QuarkRelay.isQuarkPath(uri, 'share/sharepage/detail')) {
          throw const PlaybackFailure('DIRECTORY_NOT_FOUND');
        }
        // Quark answers 404 for a share that was cancelled or banned. It is a
        // property of the share, not a network fault: callers skip it.
        if (response.statusCode == 404 &&
            QuarkRelay.isQuarkPath(uri, 'share/sharepage/token')) {
          throw const PlaybackFailure('SHARE_NOT_FOUND');
        }
        // The same answer for an address means that the file itself is gone.
        if (response.statusCode == 404 && QuarkRelay.isQuarkPath(uri, 'file/download')) {
          throw const PlaybackFailure('FILE_NOT_FOUND');
        }
        // Through the relay, Quark's own refusals arrive as JSON with a code;
        // the relay's own rejection ("forbidden") or a Worker error does not.
        if (QuarkRelay.isRelay(uri)) {
          final text = await utf8.decodeStream(response).catchError((_) => '');
          final quarkAnswer = RegExp(r'^\s*\{.*"code"\s*:', dotAll: true).hasMatch(text);
          throw PlaybackFailure(quarkAnswer ? 'QUARK_REFUSED' : 'RELAY_FAILED');
        }
        throw PlaybackFailure(_authenticationStatuses.contains(response.statusCode)
            ? 'AUTH_REQUIRED'
            : response.statusCode == 429
                ? 'RATE_LIMITED'
                : 'NETWORK_FAILED');
      }
      // A plain int list copies byte by byte and takes several times the size.
      final bytes = BytesBuilder(copy: false);
      await for (final chunk in response) {
        cancellation?.check();
        bytes.add(chunk);
        if (bytes.length > 8 * 1024 * 1024)
          throw const PlaybackFailure('RESPONSE_TOO_LARGE');
      }
      cancellation?.check();
      reusable = true;
      return utf8.decode(bytes.takeBytes());
      }
      return await Future.any([readResponse(),stopped.future.then<String>((_)=>throw PlaybackFailure(timedOut?'TIMEOUT':'CANCELLED'))]);
    } catch (e) {
      searchTrace('transportFailure', {
        'host': uri.host,
        'path': uri.path,
        'type': e.runtimeType.toString(),
        if (e is SocketException) 'osCode': e.osError?.errorCode,
        if (e is SocketException)
          'category': e.message.contains('Failed host lookup')
              ? 'dns'
              : e.message.contains('timed out')
                  ? 'timeout'
                  : 'socket',
        if (e is HttpException)
          'category': e.message.contains('before full header')
              ? 'incomplete-headers'
              : 'http'
      });
      cancellation?.check();
      if (timedOut)
        throw const PlaybackFailure('TIMEOUT');
      rethrow;
    } finally {
      releaseBackground();
      timer.cancel();
      cancellation?.detach(abort);
      _aborters.remove(abort);
      if (client != null) {
        _active.remove(client);
        if (reusable && !_closed && !stopped.isCompleted)
          _idle.add(client);
        else
          client.close(force: true);
      }
      abandoned = lease == null;
      (lease ?? acquired)?.release();
    }
  }

  @override
  Future<Map<String, dynamic>> request(Uri uri,
          {Map<String, dynamic>? body,
          Map<String, String> headers = const {},
          Cancellation? cancellation,
          void Function(List<String>)? cookies}) async =>
      Map<String, dynamic>.from(jsonDecode(await text(uri,
          body: body,
          headers: headers,
          cancellation: cancellation,
          cookies: cookies)));
  void close() {
    _closed = true;
    for(final abort in _aborters.toList()){abort();}
    for(final c in _active.toList()){c.close(force:true);}
    for (final c in _idle) {
      c.close(force: true);
    }
    _idle.clear();
  }
}
