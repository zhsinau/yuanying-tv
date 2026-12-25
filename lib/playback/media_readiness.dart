import 'playback_priority.dart';
import 'short_request_recovery.dart';
import 'quark_resolver.dart';
import 'preflight_evidence.dart';
import 'package:flutter/services.dart';
import 'dart:async';
import 'dart:io';
import 'dart:typed_data';
import 'package:pool/pool.dart';
import 'local_range_proxy.dart';
import 'manual_media_probe.dart';
import 'pansou.dart';
import 'resource.dart';
import 'search_trace.dart';
import 'network_client.dart';

/// READY requires a real small media read. Never serializes signed URL/headers.
class MediaReadiness {
  final _pool = Pool(2), _idle = <HttpClient>[];
  bool _closed = false;
  static const _native = MethodChannel('ltv/playback');
  int _sequence = 0;
  final _nativeAborts=<void Function()>{};
  Future<String?> _nativeAccount() async {
    final cookies=await _native.invokeListMethod<String>('readQuarkCookies')??[];
    for(final raw in cookies) {try{final cookie=Cookie.fromSetCookieValue(raw);if(cookie.name=='__pus')return cookie.value;}catch(_) {}}
    return null;
  }
  /// 'ZIP', 'MP4' or 'MKV'. The first bytes come over the same connection as
  /// the check before playing, which leaves servers that cannot be reached.
  Future<String> container(ResolvedMedia media, Cancellation token) async {
    if(const bool.fromEnvironment('LTV_NUVIO_TEST')) {
      try {
        if(ManualMediaProbe.zip(await _nativePrefix(media,token,anyKind:true))) return 'ZIP';
      } on PlaybackFailure catch(e) { if(e.kind!='VERIFY_UNAVAILABLE') rethrow; }
    }
    return ManualMediaProbe.inspect(media,token);
  }
  Future<void> _nativeVerify(ResolvedMedia media, Cancellation token) async {
    media.verifiedPrefix=await _nativePrefix(media,token);
  }
  Future<Uint8List> _nativePrefix(ResolvedMedia media, Cancellation token, {bool anyKind = false}) async {
    final lease = await _pool.request();
    final requestId = '${DateTime.now().microsecondsSinceEpoch}-${++_sequence}';
    final identity = media.file.identity.id;
    final clock = Stopwatch()..start();
    void abort() { _native.invokeMethod('cancelVerifyMedia', {'requestId':requestId}).catchError((Object _) => null); }
    token.attach(abort); _nativeAborts.add(abort);
    try {
      token.check(); if(_closed) throw const PlaybackFailure('CANCELLED');
      final accountBefore=await _nativeAccount();
      if(accountBefore==null)throw const PlaybackFailure('AUTH_REQUIRED');
      final data = await _native.invokeMapMethod<String,dynamic>('verifyMedia', {'requestId':requestId,'identity':identity,'size':media.file.size,'backgroundActive':PlaybackPriority.shared.activeBackground,'playbackProtected':PlaybackPriority.shared.protected,'url':media.upstream.toString(),'headers':media.headers,if(anyKind)'anyKind':true});
      token.check(); if(_closed) throw const PlaybackFailure('CANCELLED');
      if(await _nativeAccount()!=accountBefore)throw const PlaybackFailure('AUTH_REQUIRED');
      if(data?['requestId']!=requestId || data?['identity']!=identity || data?['size']!=media.file.size || data?['prefix'] is! Uint8List || (data!['prefix'] as Uint8List).length!=4096) throw const PlaybackFailure('RANGE_FAILED');
      final prefix=data['prefix'] as Uint8List;
      searchTrace('mediaReadinessSuccess',{'bytes':prefix.length,'elapsedMs':clock.elapsedMilliseconds,'transport':'okhttp'});
      return prefix;
    } on PlatformException catch(e) {
      searchTrace('mediaReadinessFailure',{'step':'NATIVE_VERIFY','kind':e.code,'elapsedMs':clock.elapsedMilliseconds});
      final failure=PlaybackFailure(e.code);
      if(!anyKind)await recordPreflightFailure(identity,'VERIFY',failure,clock.elapsedMilliseconds);
      throw failure;
    } on PlaybackFailure catch(e) {
      if(!anyKind)await recordPreflightFailure(identity,'VERIFY',e,clock.elapsedMilliseconds);
      rethrow;
    } finally { token.detach(abort); _nativeAborts.remove(abort); lease.release(); }
  }
  Future<ResolvedMedia> prepare(QuarkShareResolver quark, ShareFile selected,
      Cancellation parent, {bool manual = false,
      Future<ShareFile> Function(Cancellation)? directory,
      Future<void> Function(ResolvedMedia, Cancellation)? beforeVerify,
      bool readdressOnNetwork = false}) async {
    final recovery = ShortRequestRecovery(parent);
    final token = recovery.token;
    try {
    final account = await recovery.stage(() => quark.workspaceAccount());
      Future<void> checkAccount() async {
        recovery.check();
        if (await quark.workspaceAccount() != account) throw const PlaybackFailure('AUTH_REQUIRED');
      }
      final file = directory == null ? selected :
          await recovery.stage(() => directory(token));
      await recovery.stage(checkAccount);
      var media = await recovery.stage(() async {
        await checkAccount();
        return manual ? quark.resolveManualFile(file, token) : quark.resolveShare(file, token);
      });
      var beforeVerified = false, readdressed = false;
      await recovery.stage(() async {
        await checkAccount();
        try {
          if(beforeVerify != null && !beforeVerified) { await beforeVerify(media, token); beforeVerified = true; }
          await verify(media, token);
        }
        on PlaybackFailure catch (e) {
          // A download server that cannot be reached is usually one bad node;
          // a fresh address often lands on another. Spend the single retry
          // on a new address instead of the same one.
          final readdress = readdressOnNetwork && !readdressed && ShortRequestRecovery.network(e);
          if (e.kind == 'ADDRESS_EXPIRED' && recovery.retries == 0 || readdress) {
            // The new address has its own allowance: an earlier slow API
            // answer must not cost the switch to another server.
            if (readdress) { readdressed = true; searchTrace('mediaReadinessReaddress', {'kind': e.kind}); }
            // Spend the same retry; never refresh after identity/Range failure.
            recovery.retries++;
            await Future<void>.delayed(const Duration(milliseconds: 250));
            // Quark hands out addresses on several CDN nodes; from some home
            // networks one node does not connect at all. Up to two fresh
            // addresses, each verified on its own.
            for (var spare = readdress ? 1 : 0;; spare--) {
              await checkAccount();
              final fresh = await media.refresh(token);
              if (fresh.file.identity.id != media.file.identity.id || fresh.file.size != media.file.size)
                throw const PlaybackFailure('RANGE_FAILED');
              media = fresh;
              if(beforeVerify != null && !beforeVerified) { await beforeVerify(media, token); beforeVerified = true; }
              try {
                await verify(media, token);
                break;
              } on PlaybackFailure catch (again) {
                if (spare <= 0 || !ShortRequestRecovery.network(again)) rethrow;
                searchTrace('mediaReadinessReaddress', {'kind': again.kind, 'again': true});
                await Future<void>.delayed(const Duration(milliseconds: 250));
              }
            }
          } else { rethrow; }
        }
      });
      await recovery.stage(checkAccount);
      return media;
    } finally { recovery.close(); }
  }
  Future<void> verify(ResolvedMedia media, Cancellation token) async {
    if(const bool.fromEnvironment('LTV_NUVIO_TEST')) { await _nativeVerify(media,token); return; }
    final clock = Stopwatch()..start();
    String stage = 'POOL';
    searchTrace('mediaReadinessStart',
        {'filename': media.file.name, 'host': media.upstream.host});
    final lease = await _pool.request();
    HttpClient? client;
    var reusable = false;
    void abort() => client?.close(force: true);
    token.attach(abort);
    final deadline = Timer(const Duration(seconds: 8), abort);
    try {
      token.check();
      if (_closed) throw const PlaybackFailure('CANCELLED');
      client = _idle.isEmpty ? playbackHttpClient() : _idle.removeLast();
      client.autoUncompress = false;
      client.connectionTimeout = const Duration(seconds: 6);
      stage = 'CONNECT';
      final request = await client.getUrl(media.upstream);
      request.headers.set('Range', 'bytes=0-4095');
      request.headers.set('Accept-Encoding', 'identity');
      media.headers.forEach((k, v) {
        if (k.toLowerCase() != 'cookie' ||
            media.upstream.host.endsWith('.quark.cn'))
          request.headers.set(k, v);
      });
      stage = 'RESPONSE';
      final response = await request.close();
      searchTrace('mediaRangeResponse', {
        'filename': media.file.name,
        'status': response.statusCode,
        'contentRangeMatches': response.headers.value('content-range') ==
            'bytes 0-4095/${media.file.size}',
        'elapsedMs': clock.elapsedMilliseconds
      });
      stage = 'BYTES';
      if (response.statusCode != 206 ||
          response.headers.value('content-range') !=
              'bytes 0-4095/${media.file.size}') {
        searchTrace('readyRangeFailure', {
          'status': response.statusCode,
          'contentRangeMatches': response.headers.value('content-range') ==
              'bytes 0-4095/${media.file.size}',
          'contentLength': response.contentLength
        });
        throw const PlaybackFailure('RANGE_FAILED');
      }
      final bytes = <int>[];
      await for (final chunk in response) {
        token.check();
        bytes.addAll(chunk);
        if (bytes.length > 4096) throw const PlaybackFailure('RANGE_FAILED');
      }
      final mkv = bytes.length >= 4 &&
          bytes[0] == 0x1a &&
          bytes[1] == 0x45 &&
          bytes[2] == 0xdf &&
          bytes[3] == 0xa3;
      final mp4 = bytes.length >= 8 &&
          String.fromCharCodes(bytes.sublist(4, 8)) == 'ftyp';
      final ts = bytes.length > 188 && bytes[0] == 0x47 && bytes[188] == 0x47;
      if (bytes.length != 4096 || !(mkv || mp4 || ts))
        throw const PlaybackFailure('MEDIA_HEADER_INVALID');
      token.check();
      media.verifiedPrefix = Uint8List.fromList(bytes);
      reusable = true;
      searchTrace('mediaReadinessSuccess', {
        'filename': media.file.name,
        'bytes': bytes.length,
        'header': mkv
            ? 'MKV'
            : mp4
                ? 'MP4'
                : 'TS',
        'elapsedMs': clock.elapsedMilliseconds
      });
    } catch (e) {
      searchTrace('mediaReadinessFailure', {
        'filename': media.file.name,
        'step': stage,
        'kind': e is PlaybackFailure ? e.kind : e.runtimeType.toString(),
        'elapsedMs': clock.elapsedMilliseconds,
        if (e is SocketException) 'osCode': e.osError?.errorCode,
        if (e is SocketException)
          'category': e.message.contains('Failed host lookup')
              ? 'DNS'
              : e.message.contains('timed out')
                  ? 'TIMEOUT'
                  : 'SOCKET'
      });
      rethrow;
    } finally {
      deadline.cancel();
      token.detach(abort);
      if (client != null) {
        if (reusable && !_closed)
          _idle.add(client);
        else
          client.close(force: true);
      }
      lease.release();
    }
  }

  void close() {
    _closed = true;
    for(final abort in List<void Function()>.of(_nativeAborts)) abort();
    for (final c in _idle) {
      c.close(force: true);
    }
    _idle.clear();
  }
}
