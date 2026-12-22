import 'dart:convert';

import 'package:flauncher/models/content_item.dart';
import 'package:flauncher/playback/serial_probe_gate.dart';
import 'package:flauncher/playback/smart_preparation.dart';
import 'package:flutter_test/flutter_test.dart';

SmartCandidate cand(int ep, {int season = 1, String label = '4K DV 高码', int bytes = 6000000000, String source = 'main'}) =>
    SmartCandidate(source: source, file: '$source:$season:$ep', slot: '$season:$ep', label: label,
        bytes: bytes, codec: 'hevc', seconds: 2700, state: EvidenceState.verified);

Map<String, SmartChoice> choices(Iterable<SmartCandidate> rows) => SmartSelector.select(rows);

ContentItem douban(String id, {String title = '某剧', Map<String, String> popularity = const {}}) => ContentItem(
    id: 'douban:$id', isTv: true, title: title, overview: '', date: '2025',
    providerIds: {'douban': id}, popularity: popularity);

String episodeKey(int episode, {int season = 1, String content = 'douban:1'}) =>
    jsonEncode(['p', content, 'tv', ['episode', season, episode, null, null]]);

void main() {
  group('serialCompletion', () {
    test('Douban "N集全" means finished with N episodes', () {
      final item = douban('1', popularity: {'episodesInfo': '24集全', 'episodesInfoSubject': '1'});
      final c = serialCompletion(item, const {}, 1);
      expect(c.finished, isTrue);
      expect(c.total, 24);
    });
    test('Douban "更新至11集" means still airing even if a share declares a total', () {
      final item = douban('1', popularity: {'episodesInfo': '更新至11集', 'episodesInfoSubject': '1'});
      final c = serialCompletion(item, choices([cand(1, label: '全24集 4K')]), 1);
      expect(c.finished, isFalse);
    });
    test('Douban text for another subject is ignored', () {
      final item = douban('1', popularity: {'episodesInfo': '24集全', 'episodesInfoSubject': '2'});
      expect(serialCompletion(item, const {}, 1).finished, isNull);
    });
    test('a unique share declaration still counts as finished', () {
      final c = serialCompletion(douban('1'), choices([for (var i = 1; i <= 3; i++) cand(i, label: '全3集 4K DV')]), 1);
      expect(c.finished, isTrue);
      expect(c.total, 3);
    });
    test('planned Douban count is finished only once every episode has a candidate', () {
      final item = douban('1', popularity: {'totalEpisodes': '3', 'episodeCountSubject': '1',
        'episodeCountSource': 'douban-detail:episodes_count'});
      expect(serialCompletion(item, choices([cand(1), cand(2)]), 1).finished, isNull);
      final c = serialCompletion(item, choices([cand(1), cand(2), cand(3)]), 1);
      expect(c.finished, isTrue);
      expect(c.total, 3);
    });
    test('TMDB single-season Ended is finished; multi-season stays unknown', () {
      ContentItem tmdb(String seasons) => ContentItem(id: 'tmdb:tv:9', isTv: true, title: 'Show', overview: '', date: '2024',
          providerIds: {'tmdb': '9'}, popularity: {'tmdbStatus': 'Ended', 'tmdbSeasons': seasons, 'tmdbEpisodes': '8'});
      expect(serialCompletion(tmdb('1'), const {}, 1).total, 8);
      expect(serialCompletion(tmdb('3'), const {}, 1).finished, isNull);
    });
  });

  group('serialSlotSeason', () {
    test('uses the single discovered season, else the title', () {
      expect(serialSlotSeason('某剧 第二季', ['2:1', '2:2']), 2);
      expect(serialSlotSeason('某剧 第二季', const []), 2);
      expect(serialSlotSeason('某剧', const []), 1);
      expect(serialSlotSeason('某剧 第十二季', const []), 12);
    });
  });

  group('serialResumeEpisode', () {
    test('watched last episode moves the resume point forward', () {
      expect(serialResumeEpisode(lastEpisodeKey: episodeKey(5), lastWatched: true, season: 1), 6);
      expect(serialResumeEpisode(lastEpisodeKey: episodeKey(5), lastWatched: false, season: 1), 5);
    });
    test('unknown or other-season identities are not trusted', () {
      expect(serialResumeEpisode(lastEpisodeKey: null, lastWatched: true, season: 1), isNull);
      expect(serialResumeEpisode(lastEpisodeKey: episodeKey(5, season: 2), lastWatched: true, season: 1), isNull);
      expect(serialResumeEpisode(lastEpisodeKey: 'bad', lastWatched: true, season: 1), isNull);
    });
  });

  group('serialProbeSkip', () {
    const finished3 = SerialCompletion(true, 3, 'test');
    test('finished series with 4K high-bitrate for every episode is not re-probed', () {
      expect(serialProbeSkip(completion: finished3, choices: choices([cand(1), cand(2), cand(3)]), season: 1), 'satisfied');
    });
    test('a missing or below-standard episode keeps discovery on', () {
      expect(serialProbeSkip(completion: finished3, choices: choices([cand(1), cand(2)]), season: 1), isNull);
      expect(serialProbeSkip(completion: finished3,
          choices: choices([cand(1), cand(2), cand(3, label: '1080P')]), season: 1), isNull);
      expect(serialProbeSkip(completion: finished3,
          choices: choices([cand(1), cand(2), cand(3, label: '4K 低码')]), season: 1), isNull);
    });
    test('4K SDR counts only when declared high bitrate (unchanged rule)', () {
      expect(serialProbeSkip(completion: const SerialCompletion(true, 1, 't'),
          choices: choices([cand(1, label: '4K SDR')]), season: 1), isNull);
      expect(serialProbeSkip(completion: const SerialCompletion(true, 1, 't'),
          choices: choices([cand(1, label: '4K SDR 高码')]), season: 1), 'satisfied');
    });
    test('episodes already watched do not need better resources', () {
      final rows = choices([cand(1, label: '1080P'), cand(2, label: '1080P'), cand(3)]);
      expect(serialProbeSkip(completion: finished3, choices: rows, season: 1), isNull);
      expect(serialProbeSkip(completion: finished3, choices: rows, season: 1, resumeEpisode: 3), 'satisfied');
    });
    test('a fully watched finished series is not re-probed; rewatching re-enables it', () {
      final rows = choices([cand(1, label: '1080P'), cand(2, label: '1080P'), cand(3, label: '1080P')]);
      expect(serialProbeSkip(completion: finished3, choices: rows, season: 1, resumeEpisode: 4), 'watched');
      expect(serialProbeSkip(completion: finished3, choices: rows, season: 1, resumeEpisode: 2), isNull);
    });
    test('airing or unknown series keep the existing schedule', () {
      final rows = choices([cand(1), cand(2), cand(3)]);
      expect(serialProbeSkip(completion: const SerialCompletion(false, null, 't'), choices: rows, season: 1, resumeEpisode: 9), isNull);
      expect(serialProbeSkip(completion: SerialCompletion.unknown, choices: rows, season: 1), isNull);
    });
    test('second-season slots are matched by their own season', () {
      final rows = choices([cand(1, season: 2), cand(2, season: 2)]);
      expect(serialProbeSkip(completion: const SerialCompletion(true, 2, 't'), choices: rows, season: 2), 'satisfied');
    });
  });

  test('completeSatisfied accepts a later season declaration', () {
    final rows = choices([for (var i = 1; i <= 3; i++) cand(i, season: 2, label: '全3集 4K DV 高码')]);
    expect(SmartSelector.completeSatisfied('tv', rows), isTrue);
  });

  group('4K SDR acceptance by size or bitrate', () {
    SmartCandidate sdr({int bytes = 0, int seconds = 0, String label = '某剧 2160p SDR'}) => SmartCandidate(
        source: 'm', file: 'm:1', slot: '1:1', label: label, bytes: bytes, seconds: seconds,
        state: EvidenceState.verified);
    test('4K SDR at 20 Mbps or more is acceptable', () {
      expect(sdr(bytes: 2700 * 25 * 1000000 ~/ 8, seconds: 2700).satisfactory, isTrue);
    });
    test('4K SDR under 20 Mbps is not acceptable', () {
      expect(sdr(bytes: 2700 * 10 * 1000000 ~/ 8, seconds: 2700).satisfactory, isFalse);
    });
    test('without a duration, size decides', () {
      expect(sdr(bytes: 7 * 1024 * 1024 * 1024).satisfactory, isTrue);
      expect(sdr(bytes: 3 * 1024 * 1024 * 1024).satisfactory, isFalse);
    });
    test('1080p is never acceptable however large', () {
      expect(sdr(label: '某剧 1080p', bytes: 20 * 1024 * 1024 * 1024).satisfactory, isFalse);
    });
    test('an explicit low-bitrate label still wins', () {
      expect(sdr(label: '某剧 4K 低码', bytes: 7 * 1024 * 1024 * 1024).satisfactory, isFalse);
    });
    test('words that merely contain low/high are not quality labels', () {
      final c = sdr(label: 'Yellowstone.S01E01.2160p.HDR.mkv', bytes: 1000);
      expect(c.low, isFalse);
      expect(c.satisfactory, isTrue);
      expect(sdr(label: 'Highlander.2160p.SDR.mkv', bytes: 1000).high, isFalse);
    });
  });
}
