import 'package:flauncher/playback/frozen_movie_sources.dart';
import 'package:flauncher/playback/pansou.dart';
import 'package:flauncher/playback/pansou_servers.dart';
import 'package:flauncher/playback/resource.dart';
import 'package:flauncher/playback/search_provider.dart';
import 'package:flauncher/providers/discovery_service.dart' show DiscoveryFailure;
import 'package:flauncher/widgets/pansou_settings.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../support/fake_sites.dart';
import '../support/fixture_transport.dart';

Uri at(String text) => PanSouServers.parse(text)!;
Map<String, dynamic> merged(List<Map<String, dynamic>> rows) => {
      'code': 0,
      'data': {'total': rows.length, 'merged_by_type': {'quark': rows}}
    };
Map<String, dynamic> link(String id, {String note = '太阳雨 2026 4K', String password = ''}) =>
    {'url': 'https://pan.quark.cn/s/$id', 'password': password, 'note': note};

void main() {
  const one = MovieSourceSpec('pansou:pansou.example:8888', 0, 2);
  Future<List<ShareCandidate>> manual(FixtureTransport http) {
    final sources = FrozenMovieSources(transportFactory: (_) => http);
    addTearDown(sources.close);
    return sources.searchManual(one, target, Cancellation(), 's');
  }

  test('addresses: http by default, host and port only', () {
    expect('${PanSouServers.parse(' 192.168.1.10:8888/ ')}', 'http://192.168.1.10:8888');
    expect('${PanSouServers.parse('https://so.example.com')}', 'https://so.example.com');
    for (final bad in ['', 'ftp://a.b', 'http://a.b/path', 'http://u@a.b', 'http://a.b?x=1', 'a b']) {
      expect(PanSouServers.parse(bad), isNull, reason: bad);
    }
    expect(PanSouServers.parseAll('a.example， https://b.example\n c.example:81')!.join(' '),
        'http://a.example https://b.example http://c.example:81');
    expect(PanSouServers.parseAll('a.example http://b.example/x'), isNull);
    expect(PanSouServers.parseAll(' ，'), isNull);
  });

  test('an address saved by an earlier version is the first of several', () async {
    SharedPreferences.setMockInitialValues(
        {PanSouServers.preferenceKey: 'http://a.example:1234'});
    final prefs = await SharedPreferences.getInstance();
    final servers = PanSouServers()..load(prefs, build: 'http://other.example');
    expect(servers.addresses, [at('http://a.example:1234')]);
    await servers.add([at('https://b.example'), at('http://a.example:1234')]);
    final later = PanSouServers()..load(prefs, build: '');
    expect(later.addresses.join(' '), 'http://a.example:1234 https://b.example');
    await later.remove(at('http://a.example:1234'));
    expect(later.addresses, [at('https://b.example')]);
  });

  test('built-in addresses are saved once; cleared ones stay cleared', () async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    PanSouServers().load(prefs, build: 'http://a.example:1234');
    final later = PanSouServers()..load(prefs, build: '');
    expect(later.addresses, [at('http://a.example:1234')]);
    await later.configure(const []);
    expect((PanSouServers()..load(prefs, build: 'http://a.example:1234')).configured, false);
  });

  group('without other sources', () {
    setUp(() => FrozenMovieSources.register(() => const [], null));
    tearDown(() {
      registerFakeSites();
      FrozenMovieSources.panSou.configure([at('http://pansou.example:8888')]);
    });
    test('every server is a main source, asked at once and again deeper', () async {
      await FrozenMovieSources.panSou.configure([at('a.example'), at('b.example')]);
      final specs = FrozenMovieSources.specs;
      expect([for (final s in specs) '${s.id} ${s.staggerMs} ${s.deep} ${s.main}'], [
        'pansou:a.example 0 false true', 'pansou:b.example 0 false true',
        'pansou:a.example 0 true true', 'pansou:b.example 0 true true'
      ]);
      await FrozenMovieSources.panSou.configure(const []);
      expect(FrozenMovieSources.specs, isEmpty);
      expect(FrozenMovieSources.unconfigured, isTrue);
    });
    test('a film search keeps the plausible candidates of a main server', () async {
      final http = FixtureTransport((_) async => merged([
            for (var i = 0; i < 12; i++) link('ok$i'),
            link('trailer', note: '太阳雨 2026 预告'),
          ]));
      final sources = FrozenMovieSources(transportFactory: (_) => http);
      final rows = await sources.search(
          FrozenMovieSources.specs.first, target, Cancellation(), 'film');
      expect(rows.length, 8);
      expect(rows.map((r) => r.shareId), isNot(contains('trailer')));
      sources.close();
    });
  });

  test('the merged Quark list is read, fake hosts are dropped', () async {
    final http = FixtureTransport((_) async => merged([
          link('abc123', password: 'k9'),
          link('def456'),
          {'url': 'https://pan.qoark.cn/s/fake', 'note': '太阳雨'},
        ]));
    final rows = await manual(http);
    expect(rows.map((r) => r.shareId).toSet(), {'abc123', 'def456'});
    expect(rows.firstWhere((r) => r.shareId == 'abc123').password, 'k9');
    expect(http.calls.single['host'], 'pansou.example');
    expect(http.calls.single['body'], {'kw': '太阳雨', 'cloud_types': ['quark'], 'res': 'merge'});
  });

  test('a server that only lists results is read too', () async {
    final rows = await manual(FixtureTransport((_) async => {
          'code': 0,
          'data': {
            'results': [
              {
                'title': '太阳雨 (2026)',
                'links': [
                  {'disk_type': 'quark', 'url': 'https://pan.quark.cn/s/abc123', 'password': 'k9'},
                  {'disk_type': 'baidu', 'url': 'https://pan.baidu.com/s/xyz'},
                  {'type': 'quark', 'url': 'https://pan.quark.cn/s/def456'},
                ]
              }
            ]
          }
        }));
    expect(rows.map((r) => r.shareId).toSet(), {'abc123', 'def456'});
  });

  test('a refused or empty first answer is asked for once more, as GET', () async {
    for (final first in [
      () => throw const PlaybackFailure('NETWORK_FAILED'),
      () => merged([]),
      () => {'code': 1, 'message': 'busy'},
    ]) {
      final http = FixtureTransport((n) async => n == 1 ? first() : merged([link('abc123')]));
      expect((await manual(http)).single.shareId, 'abc123');
      expect(http.calls.last['body'], isNull);
      expect(http.calls.last['query'], {'kw': '太阳雨', 'cloud_types': 'quark', 'res': 'merge'});
    }
  });

  test('two failures are a failure; an empty answer stays an empty answer', () async {
    final broken = FixtureTransport((_) async => throw const PlaybackFailure('NETWORK_FAILED'));
    await expectLater(manual(broken), throwsA(isA<PlaybackFailure>()));
    expect(broken.calls.length, 2);
    final empty = FixtureTransport(
        (n) async => n == 1 ? merged([]) : throw const PlaybackFailure('TIMEOUT'));
    expect(await manual(empty), isEmpty);
  });

  test('a login wall or a rate limit is not asked again', () async {
    for (final kind in ['AUTH_REQUIRED', 'RATE_LIMITED']) {
      final http = FixtureTransport((_) async => throw PlaybackFailure(kind));
      await expectLater(manual(http), throwsA(isA<PlaybackFailure>()));
      expect(http.calls.length, 1, reason: kind);
    }
  });

  test('settings save the addresses that answer', () async {
    addTearDown(() => FrozenMovieSources.panSou.configure([at('http://pansou.example:8888')]));
    final http = _ByHost({'good.example'});
    await PanSouSettings.save({'address': 'good.example down.example'}, transport: http);
    expect(FrozenMovieSources.panSou.addresses.map((a) => a.host), ['pansou.example', 'good.example']);
    await expectLater(PanSouSettings.save({'address': 'down.example'}, transport: _ByHost({})),
        throwsA(isA<DiscoveryFailure>()));
    expect(FrozenMovieSources.panSou.addresses.length, 2);
  });

  test('searching without a source says which setting is missing', () async {
    await expectLater(
        SearchProviderChain([]).collect(const SearchQuery('片名'),
            accept: (_, __) async => true, cancellation: Cancellation()),
        throwsA(isA<PlaybackFailure>()
            .having((e) => e.message, 'message', contains('PanSou 地址'))));
  });
}

class _ByHost extends FixtureTransport {
  final Set<String> up;
  _ByHost(this.up) : super((_) async => merged([]));
  @override
  Future<Map<String, dynamic>> request(Uri uri,
          {Map<String, dynamic>? body,
          Map<String, String> headers = const {},
          Cancellation? cancellation,
          void Function(List<String>)? cookies}) =>
      up.contains(uri.host)
          ? super.request(uri, body: body)
          : Future.error(const PlaybackFailure('NETWORK_FAILED'));
}
