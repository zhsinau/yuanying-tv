import 'package:flauncher/playback/source_health.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  test('source health keeps a rolling window and flags a source that keeps failing', () async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final store = SourceHealthStore(prefs);
    for (var i = 0; i < 25; i++) {
      store.recordSearch('site4', 'ok', 1000 + i);
    }
    store.recordShare('site4', live: true);
    store.recordShare('site4', live: false);
    final site4 = store.sources.singleWhere((h) => h.id == 'site4');
    expect(site4.attempts, SourceHealthStore.window);
    expect(site4.successRate, 1);
    expect(site4.liveRate, 0.5);
    expect(site4.down, false);
    for (var i = 0; i < 3; i++) {
      store.recordSearch('site3', 'fail', 50);
    }
    expect(store.sources.singleWhere((h) => h.id == 'site3').down, true);
    await pumpEventQueue();
    final reloaded = SourceHealthStore(prefs);
    expect(reloaded.sources.singleWhere((h) => h.id == 'site4').liveRate, 0.5);
  });
}
