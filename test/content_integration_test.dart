import 'dart:convert';
import 'dart:async';
import 'package:flutter_test/flutter_test.dart';
import 'package:flauncher/flauncher_channel.dart';
import 'package:flauncher/models/content_item.dart';
import 'package:flauncher/providers/fongmi_search.dart';
import 'package:flauncher/providers/bilibili_recommendations.dart';
import 'package:flauncher/providers/tmdb_mapper.dart';

class _Apps extends FLauncherChannel {
  bool installed = true;
  final launches = <String>[];
  @override
  Future<List<Map<dynamic, dynamic>>> getApplications() async => installed
      ? [
          {'packageName': 'com.fongmi.android.tv', 'name': '影视'}
        ]
      : [];
  @override
  Future<void> launchApp(String packageName) async {
    launches.add(packageName);
  }
}

const _movie = ContentItem(
    id: 'test:1',
    isTv: false,
    title: '中文片名 & 特别版',
    originalTitle: 'English original',
    overview: '简介',
    date: '2026-01-01');
void main() {
  test('permission action reports immediate denial instead of silent success',
      () async {
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(BilibiliRecommendations.channel,
        (call) async {
      if (call.method == 'requestPermission') return 'denied';
      return {
        'status': 'permission_required',
        'channels': [],
        'permissionGranted': false,
        'providerPresent': true,
        'sdk': 34
      };
    });
    final service = BilibiliRecommendations(observe: false);
    await service.refresh();
    await service.requestPermission();
    expect(service.status, 'permission_required');
    expect(service.permissionMessage, contains('系统未授予'));
    expect(service.requestingPermission, isFalse);
    expect(service.diagnostics['providerPresent'], isTrue);
    service.dispose();
    messenger.setMockMethodCallHandler(BilibiliRecommendations.channel, null);
  });
  test(
      'permission progress is visible and duplicate clicks do not request twice',
      () async {
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final result = Completer<String>();
    int calls = 0;
    messenger.setMockMethodCallHandler(BilibiliRecommendations.channel,
        (call) async {
      if (call.method == 'requestPermission') {
        calls++;
        return result.future;
      }
      return {
        'status': 'no_programs',
        'channels': [],
        'permissionGranted': true
      };
    });
    final service = BilibiliRecommendations(observe: false);
    final request = service.requestPermission();
    expect(service.requestingPermission, isTrue);
    expect(service.permissionMessage, contains('正在请求'));
    await service.requestPermission();
    await Future<void>.delayed(Duration.zero);
    expect(calls, 1);
    result.complete('granted');
    await request;
    expect(service.status, 'no_programs');
    expect(service.permissionMessage, contains('权限已允许'));
    expect(service.permissionMessage, contains('没有可显示'));
    service.dispose();
    messenger.setMockMethodCallHandler(BilibiliRecommendations.channel, null);
  });
  test('unavailable and restricted TV permissions are reported explicitly',
      () async {
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    for (final status in ['permission_unavailable', 'permission_restricted']) {
      messenger.setMockMethodCallHandler(
          BilibiliRecommendations.channel,
          (call) async => call.method == 'requestPermission'
              ? status
              : {'status': status, 'channels': []});
      final service = BilibiliRecommendations(observe: false);
      await service.requestPermission();
      expect(service.status, status);
      expect(service.permissionMessage, contains('无法通过'));
      service.dispose();
    }
    messenger.setMockMethodCallHandler(BilibiliRecommendations.channel, null);
  });
  TestWidgetsFlutterBinding.ensureInitialized();
  test('shared model roundtrip preserves IDs, people, countries and ratings',
      () {
    final item = TmdbMapper.fromJson({
      'id': 1,
      'title': '中文片名',
      'original_title': 'Original',
      'release_date': '2025-01-01',
      'runtime': 123,
      'vote_average': 8.4,
      'vote_count': 100,
      'production_countries': [
        {'iso_3166_1': 'US', 'name': 'United States'}
      ],
      'genres': [
        {'name': '剧情'}
      ],
      'credits': {
        'cast': [
          {'name': '主演'}
        ],
        'crew': [
          {'job': 'Director', 'name': '导演'},
          {'job': 'Writer', 'name': '编剧'}
        ]
      },
      'poster_path': '/a.jpg',
      'backdrop_path': '/b.jpg'
    });
    final restored = ContentItem.fromJson(item.toJson());
    expect(restored.originalTitle, 'Original');
    expect(restored.runtimeMinutes, 123);
    expect(restored.countries, ['美国']);
    expect(restored.directors, ['导演']);
    expect(restored.cast, ['主演']);
    expect(restored.ratings.single.provider, 'TMDB');
    expect(restored.providerIds, {'tmdb': '1'});
    expect(restored.backdrop!.path, '/t/p/w780/b.jpg');
  });
  test(
      'FongMi handoff validates device, encodes Chinese query, never uses media',
      () async {
    final apps = _Apps();
    final requests = <Uri>[];
    final search = FongMiSearch(
        channel: apps,
        delay: (_) async {},
        request: (uri) async {
          requests.add(uri);
          expect(apps.launches, isNotEmpty);
          if (uri.path == '/device' && uri.port == 9982)
            return jsonEncode({
              'uuid': 'local-test',
              'name': 'TV',
              'type': 0,
              'ip': 'http://192.0.2.1:9982'
            });
          if (uri.path == '/device') return '{}';
          expect(uri.port, 9982);
          expect(uri.path, '/action');
          expect(uri.queryParameters, {'do': 'search', 'word': _movie.title});
          return 'OK';
        });
    await search.search(_movie);
    expect(apps.launches, ['com.fongmi.android.tv']);
    expect(requests.where((uri) => uri.path == '/action').length, 1);
    expect(requests.every((uri) => uri.host == '127.0.0.1'), isTrue);
  });
  test('FongMi cold server is retried without importing history', () async {
    var attempts = 0;
    var sent = 0;
    final search = FongMiSearch(
        channel: _Apps(),
        delay: (_) async {},
        request: (uri) async {
          if (uri.port == 9978 && uri.path == '/device' && ++attempts >= 2)
            return jsonEncode({
              'uuid': 'test',
              'name': 'TV',
              'type': 0,
              'ip': 'http://127.0.0.1:9978'
            });
          if (uri.path == '/action') {
            sent++;
            return 'OK';
          }
          throw Exception('starting');
        });
    await search.search(_movie);
    expect(sent, 1);
    expect(attempts, greaterThanOrEqualTo(2));
  });
  test('FongMi missing app reports actionable failure and no requests',
      () async {
    final search = FongMiSearch(
        channel: _Apps()..installed = false,
        request: (_) async {
          fail('No network request without installed FongMi');
        });
    await expectLater(
        search.search(_movie),
        throwsA(isA<FongMiFailure>()
            .having((e) => e.kind, 'kind', 'not_installed')));
    expect(
        FongMiSearch.queryFor(const ContentItem(
            id: 'x',
            isTv: false,
            title: ' ',
            originalTitle: 'Original',
            overview: '',
            date: '')),
        'Original');
  });
  test('Bilibili uses app published order and supplied deep link only',
      () async {
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(BilibiliRecommendations.channel,
        (call) async {
      if (call.method == 'recommendations')
        return {
          'status': 'ready',
          'channels': [
            {
              'id': 1,
              'title': '推荐',
              'programs': [
                {
                  'id': 9,
                  'title': '第二排序ID优先',
                  'packageName': 'com.xiaodianshi.tv.yst',
                  'intentUri': 'bilibili://first'
                },
                {
                  'id': 1,
                  'title': '后续推荐',
                  'packageName': 'com.xiaodianshi.tv.yst',
                  'intentUri': 'bilibili://second'
                }
              ]
            }
          ]
        };
      expect(call.method, 'openRecommendation');
      expect(call.arguments, {
        'packageName': 'com.xiaodianshi.tv.yst',
        'intentUri': 'bilibili://first'
      });
      return true;
    });
    final service = BilibiliRecommendations(observe: false);
    await service.refresh();
    expect(service.programs.map((p) => p.id), ['9', '1']);
    expect(await service.open(service.programs.first), isTrue);
    expect(
        await service.open(const PublishedProgram(
            id: 'missing',
            title: '无链接',
            packageName: 'com.xiaodianshi.tv.yst',
            intentUri: '')),
        isFalse);
    service.dispose();
    messenger.setMockMethodCallHandler(BilibiliRecommendations.channel, null);
  });
  test('Bilibili permission limitation is kept distinct from no published data',
      () async {
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(BilibiliRecommendations.channel,
        (_) async => {'status': 'permission_required', 'channels': []});
    final service = BilibiliRecommendations(observe: false);
    await service.refresh();
    expect(service.status, 'permission_required');
    expect(service.programs, isEmpty);
    service.dispose();
    messenger.setMockMethodCallHandler(BilibiliRecommendations.channel, null);
  });
}
