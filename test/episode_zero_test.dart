import 'package:flutter_test/flutter_test.dart';
import 'package:flauncher/playback/episode_zero.dart';
import 'package:flauncher/playback/smart_preparation.dart';

SmartCandidate row(int n, int mb, {String source = 'a', int seconds = 0, bool zip = false}) => SmartCandidate(
    source: source, file: '$source-$n-$mb', slot: '1:$n', label: 'S01E$n', bytes: mb * 1000000,
    seconds: seconds, zip: zip, state: EvidenceState.verified);

void main() {
  List<SmartCandidate> season(int mb, {String source = 'a'}) => [for (var n = 1; n <= 10; n++) row(n, mb, source: source)];

  test('a small clip named E00 is hidden, the episodes stay', () {
    final kept = withoutEpisodeZeroClips([row(0, 60), ...season(2000)]);
    expect(kept.map((c) => c.slot), isNot(contains('1:0')));
    expect(kept.length, 10);
  });
  test('a real episode 0 stays', () {
    expect(episodeZeroClips([row(0, 1500), ...season(2000)]), isEmpty);
    expect(episodeZeroClips([row(0, 400, seconds: 2700), ...season(2000)]), isEmpty);
  });
  test('a normal copy beside a 4K share of the same show stays', () {
    expect(episodeZeroClips([row(0, 900), ...season(1000), ...season(9000, source: 'b')]), isEmpty);
    expect(episodeZeroClips([row(0, 900, source: 'c'), ...season(1000), ...season(9000, source: 'b')]), isEmpty);
  });
  test('nothing to compare with, archives and other episodes are left alone', () {
    expect(episodeZeroClips([row(0, 60), row(1, 2000)]), isEmpty);
    expect(episodeZeroClips([row(0, 60, zip: true), ...season(2000)]), isEmpty);
    expect(episodeZeroClips([row(11, 60), ...season(2000)]), isEmpty);
  });
}
