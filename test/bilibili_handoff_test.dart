import 'dart:async';
import 'package:flutter_test/flutter_test.dart';
import 'package:flauncher/models/content_item.dart';
import 'package:flauncher/providers/bilibili_feed.dart';
import 'package:flauncher/providers/bilibili_handoff.dart';
import 'package:flauncher/providers/content_feed.dart';

class HandoffStore implements FeedStorage {
  final entries = <String, Map<String, dynamic>>{};
  int reads = 0;
  @override
  Future<Map<String, dynamic>?> read(String provider, String key) async {
    reads++;
    return entries[key];
  }

  @override
  Future<void> write(
      String provider, String key, Map<String, dynamic> value) async {
    entries[key] = value;
  }
}

class PartsClient extends PublicJsonClient {
  int calls = 0;
  Uri? requested;
  bool fail = false;
  Completer<Map<String, dynamic>>? pending;
  Map<String, dynamic> response = {
    'code': 0,
    'data': [
      {'page': 2, 'cid': 222},
      {'page': 1, 'cid': 111}
    ]
  };
  @override
  Future<Map<String, dynamic>> get(Uri uri, {required String referer}) async {
    calls++;
    requested = uri;
    if (fail) throw const FormatException('offline');
    return pending != null ? await pending!.future : response;
  }
}

ContentItem video({String aid = '117375684840130', String? cid}) => ContentItem(
        id: 'bilibili:av$aid',
        isTv: false,
        kind: 'video',
        title: 'Video',
        overview: '',
        date: '',
        providerIds: {
          'bilibiliAid': aid,
          'bilibiliBvid': 'BV1W7HY6xErH',
          if (cid != null) 'bilibiliCid': cid
        });

void main() {
  test('feed retains cid through the shared model and persistent JSON', () {
    final item = BilibiliFeedApi.mapVideo(
        {'aid': 117375684840130, 'cid': 42420996095, 'bvid': 'BV1W7HY6xErH'});
    expect(ContentItem.fromJson(item.toJson()).providerIds['bilibiliCid'],
        '42420996095');
  });
  test('explicit cid including a second part needs no network or cache read',
      () async {
    final store = HandoffStore();
    final client = PartsClient();
    final service = BilibiliHandoff(store, client: client);
    addTearDown(service.dispose);
    final first = await service.uri(video(cid: '111'));
    final second = await service.uri(video(cid: '222'));
    expect(first.queryParameters['cId'], '111');
    expect(second.queryParameters['cId'], '222');
    expect(second.queryParameters['avId'], '117375684840130');
    expect(second.scheme, 'yst');
    expect(second.host, 'com.xiaodianshi.tv.yst');
    expect(second.queryParameters['isBangumi'], '0');
    expect(client.calls, 0);
    expect(store.reads, 0);
  });
  test(
      'legacy list without cid requests pagelist by aid and persists first part across instances',
      () async {
    final store = HandoffStore();
    final client = PartsClient();
    final service = BilibiliHandoff(store, client: client);
    addTearDown(service.dispose);
    final first = await service.uri(video());
    expect(first.queryParameters['cId'], '111');
    expect(client.requested!.path, '/x/player/pagelist');
    expect(client.requested!.queryParameters, {'aid': '117375684840130'});
    final other = BilibiliHandoff(store, client: client);
    addTearDown(other.dispose);
    expect((await other.uri(video())).queryParameters['cId'], '111');
    expect(client.calls, 1);
  });
  test(
      'PGC uses episode and season without swapping media ID or making a request',
      () async {
    final client = PartsClient();
    final service = BilibiliHandoff(HandoffStore(), client: client);
    addTearDown(service.dispose);
    final item = BilibiliFeedApi.mapSeason({
      'season_id': 40509,
      'media_id': 28236214,
      'season_type': 3,
      'first_ep': {'ep_id': 451889}
    });
    final uri = await service.uri(item);
    expect(uri.queryParameters['isBangumi'], '1');
    expect(uri.queryParameters['seasonId'], '40509');
    expect(uri.queryParameters['epId'], '451889');
    expect(uri.queryParameters.containsKey('avId'), false);
    expect(client.calls, 0);
  });
  test('BV is never used as aid and media ID never replaces missing episode',
      () async {
    final client = PartsClient();
    final service = BilibiliHandoff(HandoffStore(), client: client);
    addTearDown(service.dispose);
    await expectLater(
        service.uri(video(aid: 'BV1W7HY6xErH', cid: '123')),
        throwsA(isA<BilibiliHandoffFailure>()
            .having((e) => e.code, 'code', 'missing_aid')));
    final pgc = BilibiliFeedApi.mapSeason(
        {'season_id': 40509, 'media_id': 28236214, 'season_type': 3});
    await expectLater(
        service.uri(pgc),
        throwsA(isA<BilibiliHandoffFailure>()
            .having((e) => e.code, 'code', 'missing_pgc_ids')));
    expect(client.calls, 0);
  });
  test('concurrent missing cid lookup makes one public request', () async {
    final client = PartsClient()..pending = Completer();
    final service = BilibiliHandoff(HandoffStore(), client: client);
    addTearDown(service.dispose);
    final a = service.uri(video());
    final b = service.uri(video());
    await Future<void>.delayed(Duration.zero);
    expect(client.calls, 1);
    client.pending!.complete(client.response);
    expect((await a).queryParameters['cId'], (await b).queryParameters['cId']);
  });
  test(
      'network failure has an explicit state and never poisons persistent cache',
      () async {
    final store = HandoffStore();
    final client = PartsClient()..fail = true;
    final service = BilibiliHandoff(store, client: client);
    addTearDown(service.dispose);
    await expectLater(
        service.uri(video()),
        throwsA(isA<BilibiliHandoffFailure>()
            .having((e) => e.code, 'code', 'cid_unavailable')));
    expect(store.entries, isEmpty);
    client.fail = false;
    expect((await service.uri(video())).queryParameters['cId'], '111');
    expect(client.calls, 2);
  });
  test('expired cached cid refreshes and signed 64-bit ID bounds are enforced',
      () async {
    final store = HandoffStore();
    final client = PartsClient();
    store.entries['handoff:ugc:117375684840130'] = {
      'aid': '117375684840130',
      'cid': '999',
      'saved': '2026-09-01'
    };
    final service = BilibiliHandoff(store,
        client: client, now: () => DateTime(2026, 10, 4));
    addTearDown(service.dispose);
    expect((await service.uri(video())).queryParameters['cId'], '111');
    expect(client.calls, 1);
    expect(BilibiliHandoff.numericId('9223372036854775807'), isNotNull);
    for (final value in ['0', '-1', '1&epId=2', '9223372036854775808']) {
      expect(BilibiliHandoff.numericId(value), isNull);
    }
  });
}
