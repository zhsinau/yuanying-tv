import 'package:flutter/foundation.dart';
import '../models/content_item.dart';
import 'content_feed.dart';

class BilibiliHandoffFailure implements Exception {
  final String code, message;
  const BilibiliHandoffFailure(this.code, this.message);
}

/// Public metadata only. Never requests playback streams or account/session data.
class BilibiliHandoff {
  final PublicJsonClient client;
  final FeedStorage storage;
  final DateTime Function() now;
  final _pending = <String, Future<String>>{};
  BilibiliHandoff(this.storage,
      {PublicJsonClient? client, DateTime Function()? now})
      : client = client ?? PublicJsonClient(),
        now = now ?? DateTime.now;

  static String? numericId(String? value) {
    if (value == null || !RegExp(r'^[1-9][0-9]{0,18}$').hasMatch(value))
      return null;
    return BigInt.parse(value) <= BigInt.parse('9223372036854775807')
        ? value
        : null;
  }

  Future<Uri> uri(ContentItem item) async {
    final ids = item.providerIds;
    final params = <String, String>{
      'type': '3',
      'from': 'androidlauncher',
      'stay': '0',
      'progress': '0',
    };
    if (item.contentType == 'video' || ids.containsKey('bilibiliAid')) {
      final aid = numericId(ids['bilibiliAid']);
      if (aid == null)
        throw const BilibiliHandoffFailure('missing_aid', '视频缺少有效的 aid，无法打开');
      final cid = numericId(ids['bilibiliCid']) ?? await _cid(aid);
      params.addAll({'isBangumi': '0', 'avId': aid, 'cId': cid});
    } else {
      final season = numericId(ids['bilibiliSeason']);
      final episode = numericId(ids['bilibiliEpisode']);
      if (season == null || episode == null) {
        throw const BilibiliHandoffFailure(
            'missing_pgc_ids', '内容缺少有效的 season_id 或 episode_id，无法打开');
      }
      params.addAll({'isBangumi': '1', 'seasonId': season, 'epId': episode});
    }
    return Uri(
        scheme: 'yst', host: 'com.xiaodianshi.tv.yst', queryParameters: params);
  }

  Future<String> _cid(String aid) async {
    final pending = _pending[aid];
    if (pending != null) return pending;
    final request = _fetchCid(aid);
    _pending[aid] = request;
    try {
      return await request;
    } finally {
      _pending.remove(aid);
    }
  }

  Future<String> _fetchCid(String aid) async {
    final key = 'handoff:ugc:$aid';
    try {
      final cached = await storage.read('bilibili', key);
      final saved = DateTime.tryParse('${cached?['saved']}');
      final cid = numericId(cached?['cid'] as String?);
      if (cached?['aid'] == aid &&
          cid != null &&
          saved != null &&
          now().difference(saved) >= Duration.zero &&
          now().difference(saved) < const Duration(days: 7)) return cid;
    } catch (_) {/* A cache failure does not prevent public metadata lookup. */}
    try {
      final result = await client
          .get(
              Uri.https('api.bilibili.com', '/x/player/pagelist', {'aid': aid}),
              referer: 'https://www.bilibili.com/')
          .timeout(const Duration(seconds: 18));
      if (result['code'] != 0 || result['data'] is! List)
        throw const FormatException('Unavailable parts');
      // A missing cid selects the first part; an explicit cid is never replaced.
      final parts = (result['data'] as List).whereType<Map>();
      Map? first;
      for (final part in parts) {
        if (part['page'] == 1) {
          first = part;
          break;
        }
      }
      final cid = numericId(first?['cid']?.toString());
      if (cid == null) throw const FormatException('Missing first part');
      try {
        await storage.write('bilibili', key,
            {'aid': aid, 'cid': cid, 'saved': now().toIso8601String()});
      } catch (_) {/* Successful lookup can still be handed off. */}
      debugPrint('LtvBilibiliHandoff metadata_ready aid=$aid cid=$cid');
      return cid;
    } catch (error) {
      debugPrint(
          'LtvBilibiliHandoff metadata_failed aid=$aid error=${error.runtimeType}');
      throw const BilibiliHandoffFailure(
          'cid_unavailable', '无法取得视频分 P 编号，请检查网络后重试');
    }
  }

  void dispose() => client.client.close(force: true);
}
