import 'dart:async';
import 'dart:io';
import 'dart:typed_data';
import 'network_client.dart';
import 'local_range_proxy.dart';
import 'pansou.dart';
import 'resource.dart';
import 'serial_playback.dart';

/// Manual rescue only. Container signatures never establish video tracks.
/// At most 24 reads / 2 MiB / 20 seconds; no tail scan or full download.
class ManualMediaProbe {
  static bool zip(List<int> b) => b.length >= 4 && b[0] == 80 && b[1] == 75 &&
      ((b[2] == 3 && b[3] == 4) || (b[2] == 5 && b[3] == 6) || (b[2] == 7 && b[3] == 8));
  static int uint(List<int> b, int p, int n) {
    var v = 0;
    for (var i = 0; i < n; i++) v = (v << 8) | b[p + i];
    return v;
  }
  /// Accept only a handler inside a structurally valid trak/mdia/hdlr chain.
  static bool mp4Video(List<int> b, {int depth = 0}) {
    var p = 0;
    while (p + 8 <= b.length) {
      var size = uint(b, p, 4), header = 8;
      final type = String.fromCharCodes(b.sublist(p + 4, p + 8));
      if (size == 1) {
        if (p + 16 > b.length) return false;
        size = uint(b, p + 8, 8); header = 16;
      }
      if (size < header || p + size > b.length) return false;
      final start = p + header;
      if (depth == 2 && type == 'hdlr' && size >= header + 12 &&
          String.fromCharCodes(b.sublist(start + 8, start + 12)) == 'vide') return true;
      if ((depth == 0 && type == 'trak' || depth == 1 && type == 'mdia') &&
          mp4Video(b.sublist(start, p + size), depth: depth + 1)) return true;
      p += size;
    }
    return false;
  }
  static (int, int)? vint(List<int> b, int p, {bool id = false}) {
    if (p >= b.length || b[p] == 0) return null;
    var mask = 128, n = 1;
    while ((b[p] & mask) == 0) { mask >>= 1; n++; }
    if (p + n > b.length || n > 8) return null;
    var value = id ? b[p] : b[p] & (mask - 1);
    for (var i = 1; i < n; i++) value = (value << 8) | b[p + i];
    return (value, n);
  }
  /// Parses EBML hierarchy, never searches raw payload for codec strings.
  static bool mkvVideo(List<int> b, {int level = 0}) {
    var p = 0;
    while (p < b.length) {
      final tag = vint(b, p, id: true);
      if (tag == null) return false;
      final len = vint(b, p + tag.$2);
      if (len == null) return false;
      final start = p + tag.$2 + len.$2, end = start + len.$1;
      final descend = level == 0 && tag.$1 == 0x18538067 ||
          level == 1 && tag.$1 == 0x1654ae6b || level == 2 && tag.$1 == 0xae;
      if (descend) {
        if (mkvVideo(b.sublist(start, end.clamp(start, b.length)), level: level + 1)) return true;
      } else if (level == 3 && tag.$1 == 0x83 && len.$1 == 1 && end <= b.length && b[start] == 1) {
        return true;
      }
      if (end > b.length || end <= p) return false;
      p = end;
    }
    return false;
  }

  static Future<String> inspect(ResolvedMedia media, Cancellation token) async {
    final client = playbackHttpClient()..autoUncompress = false;
    client.connectionTimeout = const Duration(seconds: 6);
    var reads = 0, bytes = 0;
    void abort() => client.close(force: true);
    token.attach(abort);
    final timer = Timer(const Duration(seconds: 20), abort);
    Future<Uint8List> read(int start, int count) async {
      token.check();
      if (++reads > 24 || count <= 0 || start < 0 || start + count > media.file.size ||
          (bytes += count) > 2 * 1024 * 1024) throw const SerialPlaybackFailure('PROBE_LIMIT', '无法在有限读取内确认视频轨道');
      final req = await client.getUrl(media.upstream);
      media.headers.forEach((k,v) { if (k.toLowerCase() != 'cookie' || media.upstream.host.endsWith('.quark.cn')) req.headers.set(k,v); });
      req.headers.set('Range', 'bytes=$start-${start + count - 1}');
      req.headers.set('Accept-Encoding', 'identity');
      final response = await req.close();
      if (response.statusCode != 206 || response.headers.value('content-range') !=
          'bytes $start-${start + count - 1}/${media.file.size}') throw const PlaybackFailure('RANGE_FAILED');
      final data = BytesBuilder(copy: false);
      await for (final chunk in response) {
        token.check(); data.add(chunk);
        if (data.length > count) throw const PlaybackFailure('RANGE_FAILED');
      }
      if (data.length != count) throw const PlaybackFailure('RANGE_FAILED');
      return data.takeBytes();
    }
    // moov can contain large sample tables. Walk box boundaries and fetch only
    // the handler, retaining the same read/byte budget, never scan payload.
    Future<bool> mp4Tracks(int start, int end, int depth) async {
      var offset = start;
      while (offset + 16 <= end) {
        final h = await read(offset, 16);
        final extended = uint(h,0,4) == 1;
        final size = extended ? uint(h,8,8) : uint(h,0,4);
        final header = extended ? 16 : 8;
        final type = String.fromCharCodes(h.sublist(4,8));
        if (size < header || offset + size > end) return false;
        if (depth == 2 && type == 'hdlr' && size >= header + 12) {
          final handler = await read(offset + header, 12);
          if (String.fromCharCodes(handler.sublist(8,12)) == 'vide') return true;
        }
        if ((depth == 0 && type == 'trak' || depth == 1 && type == 'mdia') &&
            await mp4Tracks(offset + header, offset + size, depth + 1)) return true;
        offset += size;
      }
      return false;
    }
    try {
      final prefix = await read(0, media.file.size.clamp(0, 4096));
      if (zip(prefix)) return 'ZIP';
      if (prefix.length >= 8 && String.fromCharCodes(prefix.sublist(4,8)) == 'ftyp') {
        var offset = 0;
        for (var i = 0; i < 20 && offset + 16 <= media.file.size; i++) {
          final h = await read(offset, 16);
          final size = uint(h,0,4) == 1 ? uint(h,8,8) : uint(h,0,4);
          final header = uint(h,0,4) == 1 ? 16 : 8;
          if (size < header || offset + size > media.file.size) break;
          if (String.fromCharCodes(h.sublist(4,8)) == 'moov') {
            if (await mp4Tracks(offset + header, offset + size, 0)) return 'MP4';
            break;
          }
          offset += size;
        }
      } else if (prefix.length >= 4 && uint(prefix,0,4) == 0x1a45dfa3) {
        final b = await read(0, media.file.size.clamp(0, 1024 * 1024));
        if (mkvVideo(b)) return 'MKV';
      }
      throw const SerialPlaybackFailure('VIDEO_TRACK_UNPROVEN', '未能确认真实视频轨道，可能是音频或不支持的容器');
    } finally { timer.cancel(); token.detach(abort); client.close(force: true); }
  }
}
