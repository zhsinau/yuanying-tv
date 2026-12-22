import '../playback/playback_priority.dart';
import 'dart:convert';
import 'dart:isolate';
import '../models/content_item.dart';
import '../playback/pansou.dart';
import '../playback/pooled_transport.dart';
import '../playback/episodic_parser.dart';
import '../playback/variety_catalogue.dart';
import 'content_feed.dart';

class VarietyVideo {
  final String id, title, channel;
  final int seconds;
  final int? playlistOrder;
  const VarietyVideo(this.id, this.title, this.channel, this.seconds,
      {this.playlistOrder});
  Map<String, dynamic> toJson() => {
        'id': id,
        'title': title,
        'channel': channel,
        'seconds': seconds,
        'playlistOrder': playlistOrder
      };
  factory VarietyVideo.fromJson(Map x) =>
      VarietyVideo(x['id'], x['title'], x['channel'], x['seconds'],
          playlistOrder: x['playlistOrder']);
  VarietyEpisode get episode => VarietyEpisode.parse(title);
}

/// Public metadata only. Renderer structure follows the same public objects
/// used by NewPipe; no streams, accounts, signatures or player extraction.
class VarietyYouTube {
  // Verified against publisher video pages + their public oEmbed author URLs.
  static const channels = {
    'UCfj8FsoiPFHn1gZMJaeLEDg': 'KeepRunningChina',
    'UC1pHFqCMAIHP8gr4lYGtNLA': 'MangoTV-Official',
    'UC883KJNurPvauCdi_2DppXw': 'TencentVideoShow',
    'UCRfYLoxWDlt6UmwDGzVf1yQ': 'RidetheWind2026_Official',
  };
  final PooledJsonTransport transport;
  final FeedStorage storage;
  final Cancellation token = Cancellation();
  String status = '尚未探查';
  bool partial = false;
  VarietyYouTube({FeedStorage? storage, PooledJsonTransport? transport})
      : storage = storage ?? FileFeedStorage(), transport = transport ?? PooledJsonTransport();
  static String text(dynamic value) {
    if (value is! Map) return '';
    return value['simpleText']?.toString() ??
        value['content']?.toString() ??
        (value['runs'] as List? ?? [])
            .whereType<Map>()
            .map((r) => r['text'] ?? '')
            .join();
  }

  /// Every map in document order. Collected in one pass: nested generators
  /// hand each item up through every level above it.
  static List<Map> nodes(dynamic value) {
    final out = <Map>[];
    void walk(dynamic v) {
      if (v is Map) {
        out.add(v);
        v.values.forEach(walk);
      } else if (v is List) {
        v.forEach(walk);
      }
    }
    walk(value);
    return out;
  }

  static Map initialData(String html) {
    final m = RegExp(
            r'(?:var\s+ytInitialData|window\["ytInitialData"\]|ytInitialData)\s*=\s*')
        .firstMatch(html);
    if (m == null) throw const FormatException('YouTube metadata unavailable');
    var depth = 0, quoted = false, escaped = false;
    for (var i = m.end; i < html.length; i++) {
      final c = html[i];
      if (quoted) {
        if (escaped) {
          escaped = false;
        } else if (c == r'\') {
          escaped = true;
        } else if (c == '"') {
          quoted = false;
        }
        continue;
      }
      if (c == '"') {
        quoted = true;
      } else if (c == '{') {
        depth++;
      } else if (c == '}' && --depth == 0) {
        return jsonDecode(html.substring(m.end, i + 1)) as Map;
      }
    }
    throw const FormatException('Truncated metadata');
  }

  static String normal(String value) => value
      .toLowerCase()
      .replaceAllMapped(RegExp(r'第([一二三四五六七八九十百0-9]+)季'),
          (m) => '${EpisodicParser.number(m[1]!) ?? m[1]}')
      .replaceAll(RegExp(r'[^a-z0-9\u4e00-\u9fff]'), '');
  static bool matches(ContentItem work, String title) =>
      [work.title, ...work.trustedAliases].any((name) {
        final n = normal(name);
        return n.length >= 2 && normal(title).contains(n);
      });
  static List<VarietyVideo> parse(Map data, ContentItem work,
      {bool playlist = false}) {
    final out = <String, VarietyVideo>{};
    for (final n in nodes(playlist ? data['contents'] : data)) {
      dynamic r = n[playlist ? 'playlistVideoRenderer' : 'videoRenderer'];
      final lockup = n['lockupViewModel'];
      if (r == null &&
          lockup is Map &&
          lockup['contentType'] == 'LOCKUP_CONTENT_TYPE_VIDEO') {
        final meta = lockup['metadata']?['lockupMetadataViewModel'];
        final duration = nodes(lockup['contentImage'])
            .map((x) => x['text'])
            .whereType<String>()
            .where((x) => RegExp(r'^\d+(?::\d{2}){1,2}$').hasMatch(x))
            .firstOrNull;
        final indexes = nodes(lockup['rendererContext']?['commandContext'])
            .where((x) => x['watchEndpoint'] is Map)
            .map((x) => x['watchEndpoint']['index'])
            .whereType<int>();
        r = {
          'videoId': lockup['contentId'],
          'title': meta?['title'],
          'shortBylineText': meta?['metadata'],
          'lengthText': {'simpleText': duration ?? ''},
          'index': {'simpleText': indexes.isEmpty ? '' : '${indexes.first + 1}'}
        };
      }
      if (r is! Map) continue;
      final id = '${r['videoId'] ?? ''}', title = text(r['title']);
      final byline =
          r['shortBylineText'] ?? r['longBylineText'] ?? r['ownerText'];
      final ids = nodes(byline)
          .map((x) => x['browseId'])
          .whereType<String>()
          .where(channels.containsKey)
          .toSet();
      if (!RegExp(r'^[A-Za-z0-9_-]{11}$').hasMatch(id) ||
          ids.length != 1 ||
          (!playlist && !matches(work, title))) continue;
      final length =
          text(r['lengthText']).split(':').map(int.tryParse).toList();
      if (length.isEmpty || length.any((n) => n == null)) continue;
      var seconds = 0;
      for (final n in length) seconds = seconds * 60 + n!;
      final episode = VarietyEpisode.parse(title);
      if (seconds < 120 || episode.category == '正片' && seconds < 1200) continue;
      final order = int.tryParse(text(r['index']));
      out[id] =
          VarietyVideo(id, title, ids.single, seconds, playlistOrder: order);
    }
    return out.values.toList();
  }

  static Future<Map> _offThread(String html) => Isolate.run(() => initialData(html));
  Future<Map> _page(Uri uri) async {
    token.check();
    final html=await transport.text(uri,cancellation:token,headers:{'User-Agent':'Mozilla/5.0','Accept-Language':'zh-CN,zh;q=0.9,en;q=0.7'});
    token.check();
    // A results page is about 1 MB; reading it here would freeze the page.
    final data = html.length > 64 * 1024 ? await _offThread(html) : initialData(html);
    token.check();
    return data;
  }
  Future<List<VarietyVideo>> cached(ContentItem work) async {
    final cache=await storage.read('variety-youtube-v1',work.key);
    token.check();
    try {return (cache?['items'] as List? ?? []).map((e)=>VarietyVideo.fromJson(e)).where((e)=>channels.containsKey(e.channel)).toList();}
    catch (_) {return [];}
  }
  Future<List<VarietyVideo>> discover(ContentItem work,{bool force=false}) =>
    PlaybackPriority.shared.inBackground(()=>_discover(work,force:force));
  Future<List<VarietyVideo>> _discover(ContentItem work,
      {bool force = false}) async {
    token.check();
    final cache = await storage.read('variety-youtube-v1', work.key);
    token.check();
    List<VarietyVideo> saved = [];
    try {
      saved = (cache?['items'] as List? ?? [])
          .map((e) => VarietyVideo.fromJson(e))
          .where((e) => channels.containsKey(e.channel))
          .toList();
    } catch (_) {}
    final checked = DateTime.tryParse('${cache?['checked']}');
    if (!force &&
        checked != null &&
        DateTime.now().difference(checked) < const Duration(hours: 6)) {
      status =
          cache?['partial'] == true ? '官方YouTube缓存（目录可能不完整）' : '官方YouTube目录缓存';
      return saved;
    }
    final rows = <String, VarietyVideo>{};
    try {
      final data = await _page(Uri.https('www.youtube.com', '/results',
          {'search_query': '${work.title} FULL'}));
      for (final v in parse(data, work)) rows[v.id] = v;
      final playlists = await _page(Uri.https('www.youtube.com', '/results',
          {'search_query': work.title, 'sp': 'EgIQAw=='}));
      var lists = 0;
      final listNodes = [...nodes(data), ...nodes(playlists)]
          .where((n) =>
              n.containsKey('playlistRenderer') ||
              n.containsKey('lockupViewModel'))
          .toList();
      String listTitle(Map n) {
        final r = n['playlistRenderer'] ?? n['lockupViewModel'];
        return text(
            r['title'] ?? r['metadata']?['lockupMetadataViewModel']?['title']);
      }

      int rank(String title) =>
          RegExp(r'CLIP|纯享|花絮|加更|看点', caseSensitive: false).hasMatch(title)
              ? -1
              : RegExp(r'FULL|正片|完整版', caseSensitive: false).hasMatch(title)
                  ? 1
                  : 0;
      listNodes
          .sort((a, b) => rank(listTitle(b)).compareTo(rank(listTitle(a))));
      for (final n in listNodes) {
        final r = n['playlistRenderer'] ?? n['lockupViewModel'];
        if (r is! Map || lists >= 2) continue;
        final title = text(
            r['title'] ?? r['metadata']?['lockupMetadataViewModel']?['title']);
        if (!matches(work, title)) continue;
        final owners = nodes(r)
            .map((x) => x['browseId'])
            .whereType<String>()
            .where(channels.containsKey)
            .toSet();
        if (owners.length != 1) continue;
        final id = '${r['playlistId'] ?? r['contentId'] ?? ''}';
        if (!RegExp(r'^PL[A-Za-z0-9_-]+$').hasMatch(id)) continue;
        lists++;
        final list = await _page(
            Uri.https('www.youtube.com', '/playlist', {'list': id}));
        for (final v in parse(list, work, playlist: true)) rows[v.id] = v;
        if (nodes(list).any((x) => x.containsKey('continuationItemRenderer')))
          partial = true;
      }
      // Search results are discovery evidence, never proof of a complete season.
      partial = true;
      status = rows.isEmpty
          ? '官方YouTube暂未取得已核实正片，使用夸克目录'
          : '已找到官方YouTube节目（不保证整季完整）';
      token.check();
      await storage.write('variety-youtube-v1', work.key, {
        'checked': DateTime.now().toUtc().toIso8601String(),
        'partial': partial,
        'items': (rows.isEmpty ? saved : rows.values).map((v) => v.toJson()).toList()
      });
      return rows.isEmpty ? saved : rows.values.toList();
    } catch (_) {
      token.check();
      status = '官方YouTube目录暂不可用，保留缓存并使用夸克补缺';
      partial = true;
      return rows.isNotEmpty ? rows.values.toList() : saved;
    }
  }

  void dispose() {
    token.cancel();
    transport.close();
  }
}
