import 'dart:async';
import 'dart:collection';
import 'dart:io';
import 'dart:typed_data';
import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';
import 'bounded_http.dart';

class ArtworkFailure implements Exception {
  final String kind;
  const ArtworkFailure(this.kind);
}

class PosterCache {
  static final PosterCache instance = PosterCache();
  final HttpClient _client;
  final Future<Directory> Function()? directory;
  final Set<String> allowedHosts;
  final Duration timeout;
  final ValueNotifier<int> revision = ValueNotifier(0);
  final Map<String, Future<Uint8List>> _pending = {};
  final LinkedHashMap<String, Uint8List> _memory = LinkedHashMap();
  final Queue<Completer<void>> _waiting = Queue();
  int _active = 0;
  bool _trimming = false;
  // Every page together shows several hundred posters. A small disk cache
  // evicted them while browsing, so scrolling re-downloaded what it had.
  final int maxFiles, maxBytes;
  int _sinceTrim = 0;
  String? lastFailure;
  Future<Directory>? _folder;
  PosterCache(
      {HttpClient? client,
      this.directory,
      this.allowedHosts = const {
        'image.tmdb.org',
        'img1.doubanio.com',
        'img2.doubanio.com',
        'img3.doubanio.com',
        'img9.doubanio.com',
        'i0.hdslb.com',
        'i1.hdslb.com',
        'i2.hdslb.com',
        'i.ytimg.com',
        'i1.ytimg.com',
        'i2.ytimg.com',
        'i3.ytimg.com',
        'i4.ytimg.com'
      },
      this.timeout = const Duration(seconds: 12),
      this.maxFiles = 1500,
      this.maxBytes = 150 * 1024 * 1024})
      : _client = client ?? HttpClient() {
    _client.connectionTimeout = timeout;
    _client.maxConnectionsPerHost = 3;
    _client.userAgent = 'Yuanying/1.0';
  }
  void retryFailed() {
    lastFailure = null;
    revision.value++;
  }

  Future<Directory?> _directory() async {
    try {
      return await (_folder ??= (directory != null
          ? directory!()
          : getApplicationCacheDirectory().then((root) =>
              Directory('${root.path}/content-artwork-v2')
                  .create(recursive: true))));
    } catch (_) {
      _folder = null;
      return null;
    }
  }

  Future<Uint8List> load(Uri uri) {
    final key = uri.toString();
    final bytes = _memory.remove(key);
    if (bytes != null) {
      _memory[key] = bytes;
      return Future.value(bytes);
    }
    // Do not return remove() here: its value is this same Future, which causes
    // whenComplete to await itself and leaves every successful download pending.
    return _pending.putIfAbsent(
        key,
        () => _queued(uri).whenComplete(() {
              _pending.remove(key);
            }));
  }

  Future<Uint8List> _queued(Uri uri) async {
    if (!allowedHosts.contains(uri.host) ||
        (uri.scheme != 'https' &&
            !(uri.scheme == 'http' && uri.host == '127.0.0.1')))
      throw const ArtworkFailure('invalid');
    final folder = await _directory();
    final file =
        folder == null ? null : File('${folder.path}/${_filename(uri)}');
    // A saved poster never waits behind a download.
    final saved = await _saved(file);
    if (saved != null) return _remember(uri, saved);
    if (_active >= 3) {
      final ready = Completer<void>();
      _waiting.add(ready);
      await ready.future;
    } else {
      _active++;
    }
    try {
      return _remember(uri, await _download(uri, folder, file));
    } finally {
      if (_waiting.isNotEmpty) {
        // Newest first: what is on screen now, not what was scrolled past.
        _waiting.removeLast().complete();
      } else {
        _active--;
      }
    }
  }

  Uint8List _remember(Uri uri, Uint8List data) {
    _memory[uri.toString()] = data;
    var total =
        _memory.values.fold<int>(0, (sum, bytes) => sum + bytes.length);
    while (_memory.length > 24 || total > 16 * 1024 * 1024) {
      total -= _memory.remove(_memory.keys.first)!.length;
    }
    return data;
  }

  String _filename(Uri uri) {
    if (uri.host == 'image.tmdb.org') {
      return uri.pathSegments.join('_').replaceAll(RegExp(r'[^a-zA-Z0-9._-]'), '_');
    }
    // Include host/query so different providers and artwork variants never collide.
    var hash = 0x811c9dc5;
    for (final byte in uri.toString().codeUnits) {
      hash = ((hash ^ byte) * 0x01000193) & 0xffffffff;
    }
    return '${hash.toRadixString(16)}_${uri.pathSegments.last.replaceAll(RegExp(r'[^a-zA-Z0-9._-]'), '_')}';
  }

  static bool isImage(Uint8List bytes) =>
      bytes.length > 12 &&
      ((bytes[0] == 0xff && bytes[1] == 0xd8) ||
          (bytes[0] == 0x89 &&
              bytes[1] == 0x50 &&
              bytes[2] == 0x4e &&
              bytes[3] == 0x47) ||
          (String.fromCharCodes(bytes.take(4)) == 'RIFF' &&
              String.fromCharCodes(bytes.skip(8).take(4)) == 'WEBP'));
  Future<Uint8List?> _saved(File? file) async {
    try {
      if (file != null && await file.exists()) {
        final bytes = await file.readAsBytes();
        if (isImage(bytes)) {
          _touch(file);
          return bytes;
        }
        await file.delete();
      }
    } catch (_) {}
    return null;
  }

  Future<Uint8List> _download(Uri uri, Directory? folder, File? file) async {
    Object? failure;
    for (var attempt = 0; attempt < 3; attempt++) {
      try {
        final request = await openWithin(_client, uri, timeout);
        if (uri.host.endsWith('doubanio.com')) {
          request.headers.set('Referer', 'https://movie.douban.com/');
        } else if (uri.host.endsWith('hdslb.com')) {
          request.headers.set('Referer', 'https://www.bilibili.com/');
        }
        request.headers
            .set(HttpHeaders.acceptHeader, 'image/jpeg,image/png,image/webp');
        final response = await answerWithin(request, timeout);
        if (response.statusCode != 200) {
          await response.drain<void>().timeout(timeout);
          throw ArtworkFailure('http_${response.statusCode}');
        }
        final buffer = BytesBuilder(copy: false);
        await for (final chunk in response.timeout(timeout)) {
          buffer.add(chunk);
          if (buffer.length > 5 * 1024 * 1024)
            throw const ArtworkFailure('size');
        }
        final data = buffer.takeBytes();
        if (!isImage(data)) throw const ArtworkFailure('invalid_image');
        if (file != null) {
          try {
            final staging = File('${file.path}.part');
            // No fsync: a poster damaged by a power cut is simply fetched again.
            await staging.writeAsBytes(data);
            if (await file.exists()) await file.delete();
            await staging.rename(file.path);
            // Listing the folder is not free: check it once every 50 downloads.
            if (_sinceTrim++ % 50 == 0) unawaited(_trim(folder!));
          } catch (_) {}
        }
        return data;
      } catch (error) {
        failure = error;
        if (error is ArtworkFailure &&
            (error.kind == 'http_404' || error.kind == 'size')) break;
        if (attempt < 2)
          await Future<void>.delayed(
              Duration(milliseconds: 250 * (attempt + 1)));
      }
    }
    lastFailure = failure is ArtworkFailure
        ? failure.kind
        : failure is TimeoutException
            ? 'timeout'
            : failure is HandshakeException
                ? 'tls'
                : 'network';
    throw ArtworkFailure(lastFailure!);
  }

  Future<void> invalidate(Uri uri) async {
    _memory.remove(uri.toString());
    try {
      final folder = await _directory();
      if (folder != null) {
        final file = File('${folder.path}/${_filename(uri)}');
        if (await file.exists()) await file.delete();
      }
    } catch (_) {}
  }

  /// Trimming drops the oldest files first; a poster still being shown stays young.
  void _touch(File file) {
    unawaited(() async {
      try {
        final now = DateTime.now();
        if (now.difference(await file.lastModified()).inDays >= 1)
          await file.setLastModified(now);
      } catch (_) {}
    }());
  }

  Future<void> _trim(Directory folder) async {
    if (_trimming) return;
    _trimming = true;
    try {
      final files = await folder
          .list()
          .where((entry) => entry is File && !entry.path.endsWith('.part'))
          .cast<File>()
          .toList();
      final entries = await Future.wait(
          files.map((file) async => (file, await file.stat())));
      entries.sort((a, b) => a.$2.modified.compareTo(b.$2.modified));
      var totalBytes =
          entries.fold<int>(0, (sum, entry) => sum + entry.$2.size);
      var count = entries.length;
      for (final entry in entries) {
        if (count <= maxFiles && totalBytes <= maxBytes) break;
        try {
          await entry.$1.delete();
          count--;
          totalBytes -= entry.$2.size;
        } catch (_) {}
      }
    } catch (_) {
    } finally {
      _trimming = false;
    }
  }

  void close() {
    _client.close(force: true);
    revision.dispose();
  }
}
