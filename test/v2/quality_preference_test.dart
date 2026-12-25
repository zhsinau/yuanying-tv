import 'package:flauncher/playback/quality_preference.dart';
import 'package:flauncher/playback/smart_preparation.dart';
import 'package:flutter_test/flutter_test.dart';

SmartCandidate c(String name, double gb, {int seconds = 2700}) => SmartCandidate(
    source: name, file: name, slot: '1:1', label: '剧/$name', bytes: (gb * 1e9).round(),
    seconds: seconds, codec: 'hevc', state: EvidenceState.verified);

void main() {
  tearDown(() => QualityPreference.mode = QualityMode.auto);
  final dv = c('S01E01.2160p.DV.mkv', 9), uhd = c('S01E01.2160p.HDR.mkv', 7),
      fhdBig = c('S01E01.1080p.WEB-DL.mkv', 3.2), fhdMid = c('S01E01.1080p.mkv', 1.2),
      fhdTiny = c('S01E01.1080p.x264.mkv', 0.55);
  String pick() => SmartSelector.select([dv, uhd, fhdBig, fhdMid, fhdTiny])['1:1']!.selected.file;

  test('auto keeps Dolby Vision first', () {
    expect(pick(), dv.file);
  });
  test('1080p high prefers the high-bitrate 1080p', () {
    QualityPreference.mode = QualityMode.fhdHigh;
    expect(pick(), fhdBig.file);
    expect(fhdBig.satisfactory, true);
    expect(dv.satisfactory, false);
  });
  test('1080p saver prefers about 1 to 1.5 GB per 45 minutes, never the 500 MB copy', () {
    QualityPreference.mode = QualityMode.fhdSaver;
    expect(pick(), fhdMid.file);
    expect(fhdTiny.preferenceFit < fhdBig.preferenceFit, true);
  });
  test('4K is only a fallback in 1080p modes', () {
    QualityPreference.mode = QualityMode.fhdHigh;
    expect(SmartSelector.select([dv, uhd, fhdTiny])['1:1']!.selected.file, isNot(fhdTiny.file));
    expect(SmartSelector.select([uhd, fhdBig])['1:1']!.selected.file, fhdBig.file);
  });
  test('an unlabelled 9 GB copy is not taken for a 1080p fit', () {
    QualityPreference.mode = QualityMode.fhdSaver;
    final big = c('第1期上_maxp.zip', 9.4, seconds: 0), uhd4k = c('第1期上.2160p.mkv', 5.5, seconds: 0);
    expect(SmartSelector.select([big, uhd4k])['1:1']!.selected.file, uhd4k.file);
    final timed = c('第1期上_maxp.zip', 9.4, seconds: 7200), timed4k = c('第1期上.2160p.mkv', 5.5, seconds: 7200);
    expect(SmartSelector.select([timed, timed4k])['1:1']!.selected.file, timed4k.file);
    final small = c('第1期上.mp4', 1.4, seconds: 0);
    expect(SmartSelector.select([big, uhd4k, small])['1:1']!.selected.file, small.file);
  });
  test('a maxplus copy is 4K, and saving data takes the smaller 4K', () {
    QualityPreference.mode = QualityMode.fhdSaver;
    final maxp = c('第2期上_maxplus.zip', 7.95, seconds: 7200), uhd4k = c('第2期上.mkv', 4.3, seconds: 7200);
    expect(maxp.resolution, 3840);
    expect(SmartSelector.select([maxp, uhd4k])['1:1']!.selected.file, uhd4k.file);
    QualityPreference.mode = QualityMode.auto;
    expect(SmartSelector.select([maxp, uhd4k])['1:1']!.selected.file, maxp.file);
  });
  test('a device without Dolby Vision takes any copy it can show before a Dolby Vision one', () {
    QualityPreference.mode = QualityMode.auto;
    addTearDown(() => QualityPreference.dolbyVision = true);
    final small = c('第1集.1080p.mkv', 2, seconds: 2700), hdr = c('第1集.4K.HDR.mkv', 5, seconds: 2700),
        dolby = c('第1集.4K.DV.mkv', 9, seconds: 2700), both = c('第1集.4K.DV.HDR.mkv', 6, seconds: 2700);
    String best(List<SmartCandidate> rows) => SmartSelector.select(rows)['1:1']!.selected.file;
    expect(best([small, hdr, dolby]), dolby.file);
    QualityPreference.dolbyVision = false;
    expect(best([small, hdr, dolby]), hdr.file);
    expect(best([small, dolby]), small.file);
    expect(best([dolby]), dolby.file);
    // With an HDR picture beside it, it still shows.
    expect(both.unplayable, false);
    expect(dolby.satisfactory, false);
    expect(QualityPreference.fit(height: 2160, mbps: 20, dv: true), 0);
    expect(QualityPreference.fit(height: 2160, mbps: 20, dv: true, dvOnly: true), -1);
  });
  test('stored value round trip', () {
    expect(QualityPreference.parse('fhdSaver'), QualityMode.fhdSaver);
    expect(QualityPreference.parse('nonsense'), QualityMode.auto);
  });
}
