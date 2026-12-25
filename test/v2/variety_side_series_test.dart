import 'package:flutter_test/flutter_test.dart';
import 'package:flauncher/playback/variety_catalogue.dart';

void main() {
  VarietyEpisode p(String name, [String title = '某综艺 第二季']) => VarietyEpisode.parse(name, title: title);
  test('a side series with issues of its own is not the main programme', () {
    final main = p('2026.06.27-第1期上-4K.高码率.mp4');
    expect(main.category, '正片');
    for (final name in [
      '2026.09.19-回顾特辑第1期上.mp4', '20260919(回顾特辑第1期上).mp4', '2026.09.05-福利篇第1期上.mp4',
      '2026.09.06福利篇第1期下.mp4', '2026.09.05_福利篇第1期上_4K_60fps.mp4', '番外篇 第1期上.mp4',
      '《某综艺》福利篇 EP1上.mp4',
    ]) {
      final e = p(name);
      expect(e.known, isTrue, reason: name);
      expect(e.category, isNot('正片'), reason: name);
      expect(e.key, isNot(main.key), reason: name);
    }
    expect(p('2026.09.19-回顾特辑第1期上.mp4').key, p('20260919(回顾特辑第1期上).mp4').key);
    expect(p('2026.09.19-回顾特辑第1期上.mp4').label, '第1期上 · 回顾特辑');
    expect(VarietyEpisode.visible(['2026.09.19-回顾特辑第1期上.mp4', '2026.06.27-第1期上.mp4'], p, more: false),
        ['2026.06.27-第1期上.mp4']);
  });
  test('a special that counts its own issues is not the first episode', () {
    final main = p('2026.12.29-第1期.mp4');
    for (final name in [
      '2026.12.08_限定企划第1期_4K.mp4', '2026.12.08-限定企划第1期.mp4', '2026.12.08_无损全景声第1期_4K.mp4',
      '2026.12.08-无损全景声第1期.mp4', '2026.12.15-特别企划第1期.mp4',
    ]) {
      final e = p(name);
      expect(e.known, isTrue, reason: name);
      expect(e.category, isNot('正片'), reason: name);
      expect(e.key, isNot(main.key), reason: name);
    }
    expect(p('2026.12.08_限定企划第1期_4K.mp4').key, p('2026.12.08-限定企划第1期.mp4').key);
    expect(p('2026.12.08_限定企划第1期_4K.mp4').key, isNot(p('2026.12.08_无损全景声第1期_4K.mp4').key));
    // Named as a sound format, it says nothing about the programme.
    for (final name in ['某综艺.4K.全景声.第1期.mp4', '2026.12.29-第1期-无损全景声.mp4', '某综艺 杜比全景声第1期.mp4']) {
      expect(p(name).category, '正片', reason: name);
    }
  });
  test('a segment named right against the number is not the issue, and never hides its parts', () {
    const names = [
      '2025-10-31 第6期上：酷滕天放给东北的情书感动孟子义.mp4', '2025-11-02 第6期不好笑惩罚室：孟子义辣评闫佩伦演技？.mp4',
      '2025-11-03 第6期喜人课间游戏时间：张兴朝“暴打”土豆吕严.mp4', '2025-11-06 第6期喜人聚会：蒋易孙天宇狼人杀“反目成仇”？.mp4',
      '2025.09.28_第1期展演版.mp4', '2025.10.02_第1期喜人聚会.mp4', '2025-09-27 第1期下：张若昀突然搞抽象辛芷蕾傻眼.mp4',
      '2025-10-23 第4期现在开始喜人聚会：张呈张兴朝电疗仪贴脸唱歌.mp4', '2025-10-04 专门陪你看：张兴朝还原技能五子棋名场面.mp4',
      '2025-10-04 团长密谋合集：团长战局分析抢人大战一触即发.mp4',
    ];
    VarietyEpisode q(String n) => p(n, '喜人奇妙夜2');
    expect(names.where((n) => q(n).category == '正片'), [names[0], names[6]]);
    expect(VarietyEpisode.visible(names, q, more: false),
        [names[6], names[7], names[0]], reason: 'issue 4 has nothing else here, so it shows under its own name');
    expect(q(names[7]).label, '第4期 · 现在开始喜人聚会');
  });
  test('titles and quality words after the number stay with the issue', () {
    for (final name in [
      '第1期：喜剧之夜.mp4', '第1期 谁是卧底：大结局.mp4', '第1期张若昀突然搞抽象.mp4', '第1期完整版.mp4', '第1期臻彩.mp4',
      '第12期总决赛：冠军诞生.mp4', '第10期大结局.mp4', '2026-12-08-好好好加载中.mkv', '第1期（上）：开场.mp4', '第1期上酷滕天放：情书.mp4',
    ]) {
      expect(p(name).category, '正片', reason: name);
    }
  });
  test('main programmes stay in front', () {
    for (final name in ['第3期上：回顾青春.mp4', '20260627 第1期 福利大放送.mp4', '某综艺第九季第1期上.mp4', 'S01E03.mkv']) {
      expect(p(name).category, '正片', reason: name);
    }
    // The show itself is called that.
    expect(p('一起番外第1期.mp4', '一起番外').category, '正片');
  });
}
