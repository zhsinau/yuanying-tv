import 'package:flauncher/models/content_item.dart';
import 'package:flauncher/playback/context_qualification.dart';
import 'package:flauncher/playback/variety_catalogue.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  const show = ContentItem(id: 'v', title: '现在就出发 第四季', date: '2026', overview: '',
      isTv: true, kind: 'variety', trustedAliases: ['Natural High Season 4']);
  bool foreign(String name) => ContextQualifier.foreignSceneTitle(show, name);
  test('another show inside a mislabelled share is rejected', () {
    expect(foreign('Good.Partner.S02E01.2026.1080p.Viu.WEB-DL.AAC2.0.H.264.mkv'), isTrue);
    expect(foreign('London.Only.Murders.S06E01.2160p.mkv'), isTrue);
  });
  test('the show itself and plain Chinese names stay', () {
    expect(foreign('Natural.High.S04E01.2026.2160p.WEB-DL.mkv'), isFalse);
    expect(foreign('现在就出发 第4季 第1期.mp4'), isFalse);
    expect(foreign('20261010第1期上.mp4'), isFalse);
    expect(foreign('S04E01.mkv'), isFalse);
    expect(foreign('E01.2160p.mkv'), isFalse);
  });
  test('a failed whole programme no longer hides its YouTube parts', () {
    final rows = ['第6期', '第6期上', '第6期下'];
    VarietyEpisode p(String t) => VarietyEpisode.parse(t);
    // Both halves listed: the programme shows as broadcast, the whole copy moves to 更多内容.
    expect(VarietyEpisode.visible(rows, p, more: false), ['第6期上', '第6期下']);
    // One half alone does not cover the programme: the whole copy stays in front.
    expect(VarietyEpisode.visible(['第6期', '第6期上'], p, more: false), ['第6期']);
    expect(VarietyEpisode.visible(['第6期', '第6期上'], p, more: false, failedWhole: {p('第6期').base}).toSet(),
        {'第6期', '第6期上'});
  });
  test('TMDB air dates place date-named programmes; unmatched dates leave the main list', () {
    const air = {'2026-11-14': '第6期上', '2026-11-15': '第6期下', '2026-12-12': '第10期上'};
    VarietyEpisode p(String t) => VarietyEpisode.dated(VarietyEpisode.parse(t), air);
    expect(p('现在就出发4 20261114.mp4').key, VarietyEpisode.parse('第6期上').key);
    expect(p('20261212 纯享.mkv').label, '第10期上 · 纯享');
    expect(p('现在就出发 2026-09-25.mp4').category, '未核实日期');
    expect(p('第6期下.mp4').key, VarietyEpisode.parse('第6期下').key);
    final rows = ['第6期上', '20261115', '20260925'];
    expect(VarietyEpisode.visible(rows, p, more: false), ['第6期上', '20261115']);
    // Without TMDB dates nothing changes.
    expect(VarietyEpisode.dated(VarietyEpisode.parse('20260925'), const {}).category, '正片');
  });
}
