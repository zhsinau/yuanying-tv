import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:flauncher/playback/playback_controller.dart';
import 'package:flauncher/playback/movie_watch_state.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => SharedPreferences.setMockInitialValues({}));
  test('explicit player selection persists and rejects unknown targets', () async {
    final prefs = await SharedPreferences.getInstance();
    final controller = PlaybackController(prefs, MovieWatchStateStore(prefs));
    expect(controller.playerPackage, PlaybackController.officialPlayer);
    await controller.setPlayerPackage(PlaybackController.experimentalPlayer);
    expect(controller.playerPackage, PlaybackController.experimentalPlayer);
    expect(prefs.getString('playback.playerPackage'), PlaybackController.experimentalPlayer);
    await expectLater(controller.setPlayerPackage('unknown.player'), throwsArgumentError);
    expect(controller.playerPackage, PlaybackController.experimentalPlayer);
    await controller.setPlayerPackage(PlaybackController.officialPlayer);
    expect(controller.playerPackage, PlaybackController.officialPlayer);
    controller.dispose();
  });
}
