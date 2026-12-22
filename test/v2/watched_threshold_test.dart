import 'package:flauncher/playback/movie_watch_state.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  const min = 60000;
  test('a 45-minute episode left in its last five minutes is watched', () {
    expect(watchedThrough(41 * min, 45 * min), true);
    expect(watchedThrough(39 * min, 45 * min), false);
  });
  test('92% counts for long films', () {
    expect(watchedThrough(111 * min, 120 * min), true);
    expect(watchedThrough(105 * min, 120 * min), false);
  });
  test('a short clip needs three quarters seen', () {
    expect(watchedThrough(1 * min, 4 * min), false);
    expect(watchedThrough(3 * min, 4 * min), true);
  });
  test('impossible positions are not watched', () {
    expect(watchedThrough(-1, 10), false);
    expect(watchedThrough(11, 10), false);
    expect(watchedThrough(0, 0), false);
  });
}
