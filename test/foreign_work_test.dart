import 'package:flauncher/playback/playback_controller.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('a work is foreign only when its places are known and none speaks Chinese', () {
    expect(PlaybackController.foreignWork(['美国', '英国']), isTrue);
    expect(PlaybackController.foreignWork(['日本']), isTrue);
    expect(PlaybackController.foreignWork([]), isFalse);
    expect(PlaybackController.foreignWork(['中国大陆']), isFalse);
    expect(PlaybackController.foreignWork(['美国', '中国香港']), isFalse);
    expect(PlaybackController.foreignWork(['US', 'CN']), isFalse);
  });
}
