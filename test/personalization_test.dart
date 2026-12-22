import 'package:flutter/services.dart';
import 'dart:convert';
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
