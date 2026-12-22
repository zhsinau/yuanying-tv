import 'package:flutter_test/flutter_test.dart';
import 'package:flauncher/playback/context_qualification.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('a short Chinese title glued after another character is another work', () async {
    await ContextQualifier.load();
    for (final label in ['九重紫', '九重紫 4K 全34集', '九重紫/98-九重 S01E13.2024.2160p.mkv']) {
      expect(ContextQualifier.titleMatch('重紫', label), false, reason: label);
    }
    for (final label in [
      '重紫',
      '【国剧】重紫 (2023)',
      '[重紫][2023][全40集][国语中字][4K-2160P][32G]',
      '重紫（2023）全40集',
      'C-重紫 40集全 (2023)',
      '国剧重紫 2023',
      '电视剧：重紫',
      '重紫.The.Journey.of.Chongzi.S01E01.2023.2160p.mp4',
    ]) {
      expect(ContextQualifier.titleMatch('重紫', label), true, reason: label);
    }
  });
  test('a prepared copy from a glued-title folder is recognised as foreign', () async {
    await ContextQualifier.load();
    const titles = ['重紫'];
    expect(ContextQualifier.gluedTitle(titles, '九重紫'), true);
    expect(ContextQualifier.gluedTitle(titles, '重紫 (2023)'), false);
    expect(ContextQualifier.gluedTitle(titles, '【国剧】重紫 (2023)'), false);
    expect(ContextQualifier.gluedTitle(titles, '其他剧集'), false);
  });
}
