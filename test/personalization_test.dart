import 'package:flutter/services.dart';
import 'dart:async';
import 'dart:convert';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:flauncher/models/content_item.dart';
import 'package:flauncher/providers/personalization.dart';

ContentItem movie(String id,
        {String title = '',
        double rating = 8,
        List<String> genres = const ['悬疑'],
        bool tv = false,
        String? kind}) =>
    ContentItem(
        id: id,
        isTv: tv,
        kind: kind,
        title: title.isEmpty ? id : title,
        overview: '',
        date: '2025',
        genres: genres,
        ratings: [ContentRating('Douban', rating, votes: 100)],
        providerIds: {'douban': id});

/// Three saved viewers with different tastes, as an existing device has them.
Map<String, Object> threeViewers() => {
      'personalization.v1': jsonEncode({
        'active': 'dad',
        'profiles': [
          const ViewerProfile('dad', '甲', highRating: true, movieSeeds: ['悬疑', '爱情', '剧情'], tvSeeds: ['悬疑', '犯罪'], favorites: ['F1', '给阿嬷的一封信', '欢迎来到龙餐馆', '主角', '边水往事', '绝命毒师', '无耻之徒']),
          const ViewerProfile('mom', '乙', tvSeeds: ['恋爱综艺']),
          const ViewerProfile('daughter', '丙', highRating: true, movieSeeds: ['动画', '美食纪录片'], tvSeeds: ['美食纪录片']),
        ],
        'data': {},
      })
    };

void main() {
  test('a new device starts with one neutral viewer', () async {
    SharedPreferences.setMockInitialValues({});
    final p = Personalization(await SharedPreferences.getInstance());
    expect(p.profiles.map((v) => v.name), ['观众 1']);
    expect(p.active.favorites, isEmpty);
    expect(p.active.movieSeeds, isEmpty);
    p.dispose();
  });
  test(
      'three batch changes replace all ten, and rotation is profile/session only',
      () async {
    final p = Personalization(await SharedPreferences.getInstance());
    final pool = List.generate(
        45,
        (i) => movie('rotation-$i',
            rating: i < 5 ? 9.8 : 8,
            genres: i < 5 ? ['悬疑', '爱情', '剧情'] : ['剧情']));
    final shown = <String>{};
    for (var round = 0; round < 4; round++) {
      final batch = p.rank(pool);
      final keys = batch.map((r) => r.item.id).toSet();
      expect(keys, hasLength(10));
      expect(keys.intersection(shown), isEmpty);
      shown.addAll(keys);
      await p.rememberBatch(batch);
      expect(p.rank(pool).map((r) => r.item.id), batch.map((r) => r.item.id));
      if (round < 3) await p.nextBatch();
    }
    final dadLast = p.rank(pool).map((r) => r.item.id).toSet();
    await p.nextBatch();
    expect(p.rank(pool).map((r) => r.item.id).toSet().intersection(dadLast),
        isEmpty);
    await p.switchProfile('mom');
    expect(p.rank(pool), hasLength(10));
    p.dispose();
  });
  test('multiple unfinished works remain isolated after other profiles play',
      () async {
    final p = Personalization(await SharedPreferences.getInstance());
    for (final profile in ['dad', 'mom', 'daughter']) {
      for (var work = 0; work < 10; work++) {
        final item = movie('$profile-work-$work');
        for (var i = 0; i <= 10; i++) {
          p.applyObservation({
            'profileId': profile,
            'item': item.toJson(),
            'title': item.title,
            'artist': '第一集',
            'state': 3,
            'time': 100000 + i * 15000,
            'position': 500000 + i * 15000,
            'duration': 7200000
          });
        }
      }
    }
    await p.switchProfile('mom');
    expect(p.continueWatching, hasLength(10));
    await p.switchProfile('daughter');
    expect(p.continueWatching, hasLength(10));
    await p.switchProfile('dad');
    expect(p.continueWatching, hasLength(10));
    expect(p.continueWatching.every((h) => h['profileId'] == 'dad'), true);
    final prefs = p.preferences;
    p.dispose();
    final restored = Personalization(prefs);
    await restored.collectObservations();
    expect(restored.continueWatching, hasLength(10));
    restored.dispose();
  }, tags: 'historical-v1');
  test(
      'each profile retains only its ten most recent watched works, including migration',
      () async {
    final prefs = await SharedPreferences.getInstance();
    final p = Personalization(prefs);
    for (var work = 0; work < 12; work++) {
      final item = movie('bounded-$work');
      for (var i = 0; i <= 10; i++) {
        p.applyObservation({
          'profileId': 'dad',
          'item': item.toJson(),
          'title': item.title,
          'artist': '',
          'state': 3,
          'time': 100000 + work * 200000 + i * 15000,
          'position': 10000 + i * 15000,
          'duration': 7200000
        });
      }
    }
    expect(p.continueWatching, hasLength(10));
    final ids = p.continueWatching.map((h) => (h['item'] as Map)['contentId']);
    expect(ids, isNot(contains('bounded-0')));
    expect(ids, isNot(contains('bounded-1')));
    expect(ids, contains('bounded-11'));
    await p.switchProfile('mom'); // persists the bounded state
    await p.switchProfile('dad');
    p.dispose();
    final restored = Personalization(prefs);
    await restored.collectObservations();
    expect(restored.continueWatching, hasLength(10));
    restored.dispose();
  }, tags: 'historical-v1');
  test('resume follows an in-flight stale snapshot with a fresh collection',
      () async {
    final baseline = Completer<List<dynamic>>();
    var calls = 0;
    final item = movie('resumed-watch');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(const MethodChannel('ltv/content'),
            (call) async {
      if (call.method != 'consumeMediaObservations') return true;
      calls++;
      if (calls == 1) return baseline.future;
      return [
        for (var i = 0; i <= 10; i++)
          {
            'profileId': 'dad',
            'title': item.title,
            'item': item.toJson(),
            'artist': '',
            'time': 100000 + i * 15000,
            'position': 1000 + i * 15000,
            'duration': 7200000,
            'state': 3,
          }
      ];
    });
    final people = Personalization(await SharedPreferences.getInstance());
    await Future<void>.delayed(Duration.zero);
    people.didChangeAppLifecycleState(AppLifecycleState.resumed);
    baseline.complete([]);
    await Future<void>.delayed(Duration.zero);
    await people.collectObservations();
    expect(calls, greaterThanOrEqualTo(2));
    expect(people.continueWatching.single['watchedSeconds'], 150);
    people.dispose();
  }, tags: 'historical-v1');
  test(
      'valid viewing survives idle metadata, persists and remains profile-owned',
      () async {
    SharedPreferences.setMockInitialValues(threeViewers());
    final prefs = await SharedPreferences.getInstance();
    final p = Personalization(prefs), item = movie('new-session');
    await p.collectObservations();
    for (var i = 0; i <= 10; i++) {
      p.applyObservation({
        'profileId': 'dad',
        'title': item.title,
        'item': item.toJson(),
        'time': 100000 + i * 15000,
        'position': 600000 + i * 15000,
        'duration': 7200000,
        'state': 3,
        'artist': '第一集'
      });
    }
    expect(p.continueWatching.single['watchedSeconds'], 150);
    p.applyObservation({
      'profileId': 'dad',
      'title': item.title,
      'item': item.toJson(),
      'time': 260000,
      'position': 0,
      'duration': -1,
      'state': 1,
      'artist': '第一集'
    });
    expect(p.continueWatching.single['position'], 750000);
    await p.switchProfile('mom');
    expect(p.continueWatching, isEmpty);
    await p.switchProfile('dad');
    p.dispose();
    final restored = Personalization(prefs);
    await restored.collectObservations();
    expect(restored.continueWatching.single['profileId'], 'dad');
    restored.dispose();
  }, tags: 'historical-v1');
  test(
      'editable preferences enter ranking and survive restart and learning reset',
      () async {
    SharedPreferences.setMockInitialValues(threeViewers());
    final prefs = await SharedPreferences.getInstance();
    final p = Personalization(prefs);
    await p.switchProfile('mom');
    final comedy = movie('comedy', genres: ['喜剧']),
        crime = movie('crime', genres: ['犯罪']);
    await p.saveInitialPreferences('mom', genres: ['喜剧'], types: ['movie']);
    expect(p.rank([crime, comedy]).first.item.id, 'comedy');
    await p.saveInitialPreferences('mom', genres: ['犯罪'], types: ['movie']);
    expect(p.rank([comedy, crime]).first.item.id, 'crime');
    await p.feedback(comedy, watched: true);
    await p.resetLearning();
    expect(p.rank([comedy, crime]), hasLength(2));
    expect(p.active.movieSeeds, ['犯罪']);
    expect(p.active.contentTypes, ['movie']);
    p.dispose();
    final restored = Personalization(prefs);
    await restored.collectObservations();
    expect(restored.active.movieSeeds, ['犯罪']);
    expect(restored.profiles.firstWhere((p) => p.id == 'dad').movieSeeds,
        contains('悬疑'));
    restored.dispose();
  });
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() {
    SharedPreferences.setMockInitialValues(threeViewers());
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
            const MethodChannel('ltv/content'),
            (call) async =>
                call.method == 'consumeMediaObservations' ? <dynamic>[] : true);
  });
  test('profiles and feedback remain isolated and survive restart', () async {
    final prefs = await SharedPreferences.getInstance(), item = movie('a');
    final p = Personalization(prefs);
    expect(p.profiles.map((p) => p.name), ['甲', '乙', '丙']);
    await p.feedback(item, watched: false);
    expect(p.rank([item]), isEmpty);
    await p.switchProfile('mom');
    expect(p.rank([item]), isNotEmpty);
    await p.addProfile('爷爷');
    final id = p.activeId;
    p.dispose();
    final restored = Personalization(prefs);
    expect(restored.activeId, id);
    await restored.switchProfile('dad');
    expect(restored.rank([item]), isEmpty);
    restored.dispose();
  });
  test('quality floor, explicit seeds and watched suppression affect ranking',
      () async {
    final p = Personalization(await SharedPreferences.getInstance());
    final seed = movie('suspense'),
        other = movie('other', genres: ['动作']),
        bad = movie('bad', rating: 5);
    expect(p.rank([other, bad, seed]).first.item.id, seed.id);
    expect(p.rank([other, bad, seed]).any((r) => r.item.id == bad.id), false);
    await p.feedback(seed, watched: true);
    expect(p.rank([seed, other]).map((r) => r.item.id), ['other']);
    p.dispose();
  });
  test('seek jumps and long observation gaps never count as actual viewing',
      () async {
    final p = Personalization(await SharedPreferences.getInstance()),
        item = movie('observe');
    Map<String, dynamic> sample(int time, int position,
            {String profile = 'dad'}) =>
        {
          'profileId': profile,
          'item': item.toJson(),
          'title': item.title,
          'artist': '',
          'state': 3,
          'time': time,
          'position': position,
          'duration': 7200000,
        };
    p.applyObservation(sample(100000, 0));
    p.applyObservation(sample(115000, 4000000)); // seek jump
    expect(p.continueWatching, isEmpty);
    expect(p.learned, isEmpty);
    p.applyObservation(
        sample(500000, 4015000)); // process not observed for >45 seconds
    expect(p.continueWatching, isEmpty);
    for (var i = 1; i <= 10; i++) {
      p.applyObservation(sample(500000 + i * 15000, 4015000 + i * 15000));
    }
    expect(p.continueWatching.single['watchedSeconds'], 150);
    expect(p.continueWatching.single['completed'], false);
    expect(p.learned['悬疑'], greaterThan(0));
    await p.switchProfile('mom');
    expect(p.continueWatching, isEmpty);
    p.applyObservation(
        sample(665000, 4180000)); // owned by dad even after switching
    expect(p.continueWatching, isEmpty);
    p.dispose();
  }, tags: 'historical-v1');
  test(
      'a high completion requires observed viewing, and a brief exit stays hidden',
      () async {
    final p = Personalization(await SharedPreferences.getInstance()),
        item = movie('complete');
    for (var i = 0; i <= 24; i++) {
      p.applyObservation({
        'profileId': 'dad',
        'item': item.toJson(),
        'title': item.title,
        'artist': '',
        'state': 3,
        'time': 100000 + i * 15000,
        'position': i * 15000,
        'duration': 360000
      });
    }
    expect(p.continueWatching, isEmpty);
    expect(p.rank([item]), isEmpty);
    p.dispose();
  });
  test(
      'merge preserves native fields/ratings and refuses conflicting provider IDs',
      () {
    final native = movie('d', title: '同一作品');
    final tmdb = ContentItem(
        id: 'tmdb:2',
        isTv: false,
        title: '同一作品',
        overview: '补充简介',
        date: '2025',
        ratings: const [ContentRating('TMDB', 7.8)],
        providerIds: const {'tmdb': '2'});
    final result = mergeCandidates([tmdb, native]);
    expect(result, hasLength(1));
    expect(result.single.id, 'd');
    expect(result.single.ratings.map((r) => r.provider), ['Douban', 'TMDB']);
    expect(result.single.overview, '补充简介');
    expect(mergeCandidates([native, movie('d2', title: '同一作品')]), hasLength(2));
  });
  test(
      'sparse and brand-new profiles fill ten from quality fallback candidates',
      () async {
    final people = Personalization(await SharedPreferences.getInstance());
    final candidates =
        List.generate(35, (i) => movie('fallback-$i', genres: ['剧情']));
    final bad = movie('bad-filler', rating: 4);
    for (final id in ['dad', 'mom', 'daughter']) {
      await people.switchProfile(id);
      expect(people.rank([...candidates, bad]), hasLength(10));
      expect(people.rank([...candidates, bad]).any((r) => r.item.id == bad.id),
          false);
      expect(people.rank(candidates, limit: 80), hasLength(35));
    }
    await people.addProfile('新用户');
    expect(people.rank(candidates), hasLength(10));
    people.dispose();
  });
  test(
      'recording a batch cannot change its ranking until next-batch is requested',
      () async {
    final p = Personalization(await SharedPreferences.getInstance());
    final candidates = List.generate(30, (i) => movie('choice-$i'));
    final first = p.rank(candidates);
    await p.rememberBatch(first);
    expect(
        p.rank(candidates).map((r) => r.item.id), first.map((r) => r.item.id));
    await p.nextBatch();
    final second = p.rank(candidates);
    await p.rememberBatch(second);
    expect(
        p.rank(candidates).map((r) => r.item.id), second.map((r) => r.item.id));
    expect(second.map((r) => r.item.id).toList(),
        isNot(first.map((r) => r.item.id).toList()));
    p.dispose();
  });
}
