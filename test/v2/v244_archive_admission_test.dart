import 'package:flutter_test/flutter_test.dart';
import 'package:flauncher/playback/archive_rescue.dart';
import 'package:flauncher/playback/candidate_display_policy.dart';
import 'package:flauncher/playback/context_qualification.dart';
import 'package:flauncher/playback/resource.dart';
import 'v244_episodic_test.dart' show movie;

ShareFile archive(String name, {String source = '测试电影 2026',
    String? path}) => ShareFile(share: ShareCandidate(shareId: 'a', name: source,
    source: 'fixture'), id: name, parentId: 'p', name: name, size: 4000000000,
    path: path ?? '/未知目录/$name');
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(ContextQualifier.load);
  test('ZIP RAR 7z are recoverable display candidates, never video or automatic rescue proof', () {
    for (final extension in ['zip', 'RAR', '7z']) {
      final f = archive('包.$extension');
      expect(RecoverableArchivePolicy.admit(movie, f), true);
      expect(f.isVideo, false);
      expect(ArchiveRescue.eligible(movie, f), false);
      expect(ContextQualifier.qualify(movie, f, [f]).confirmed, false);
    }
  });
  test('precise parent keeps abbreviated archive with weak source recoverable', () {
    final f = archive('简称.zip', source: '影视资源',
        path: '/测试电影 (2026)/简称.zip');
    expect(RecoverableArchivePolicy.admit(movie, f), true);
    expect(ArchiveRescue.eligible(movie, f), false);
  });
  test('unrelated unsupported episodic extras and explicit identity conflicts stay rejected', () {
    for (final f in [
      archive('包.tar'), archive('海报.jpg'), archive('字幕.srt'),
      archive('包.zip', source: '其他作品'),
      archive('测试电影.2025.zip'), archive('测试电影.S01E01.zip'),
      archive('测试电影.trailer.zip'),
      archive('测试电影.tt7654321.zip')
    ]) {
      expect(RecoverableArchivePolicy.admit(movie, f), false, reason: f.name);
    }
  });
}

