import 'dart:io';
import 'package:flauncher/playback/variety_catalogue.dart';
import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';
import 'package:flauncher/providers/variety_youtube.dart';
import 'package:flauncher/models/content_item.dart';

void main() {
  test('real public official video metadata across six programmes', () {
    final samples = jsonDecode(
        File('test/fixtures/9017/youtube-real-metadata.json')
            .readAsStringSync()) as List;
    final result = <String, int>{};
    for (final sample in samples) {
      final work = ContentItem(
          id: sample['title'],
          title: sample['title'],
          overview: '',
          date: '2026',
          isTv: true,
          kind: 'variety');
      final rows = VarietyYouTube.parse(sample['data'], work);
      result[work.title] = rows.length;
      expect(rows.every((v) => VarietyYouTube.channels.containsKey(v.channel)),
          true);
    }
    expect(result['心动的信号第九季'], greaterThan(0));
    expect(result['奔跑吧第十三季'], greaterThan(0));
    expect(result['乘风2026'], greaterThan(0));
    print('Public metadata accepted counts: $result');
  });
  test('numeric suffix is not silently invented as a full episode', () {
    expect(VarietyEpisode.parse('心动的信号 EP1-1').known, false);
  });
  test(
      'HTML JSON extraction respects braces inside strings; incomplete metadata fails',
      () {
    final data = {
      'title': 'brace } and escaped " text',
      'nested': {'x': 1}
    };
    expect(
        VarietyYouTube.initialData(
            '<script>var ytInitialData = ${jsonEncode(data)};</script>'),
        data);
    expect(() => VarietyYouTube.initialData('var ytInitialData = {"x":'),
        throwsFormatException);
  });
  test(
      'title alone cannot establish official identity; short clips are rejected',
      () {
    final work = ContentItem(
        id: 'v',
        title: '乘风2026',
        overview: '',
        date: '2026',
        isTv: true,
        kind: 'variety');
    Map row(String channel, String duration) => {
          'videoRenderer': {
            'videoId': 'FNqaysL-vpc',
            'title': {'simpleText': 'FULL乘风2026 第1期上'},
            'shortBylineText': {
              'runs': [
                {
                  'text': '官方',
                  'navigationEndpoint': {
                    'browseEndpoint': {'browseId': channel}
                  }
                }
              ]
            },
            'lengthText': {'simpleText': duration}
          }
        };
    expect(VarietyYouTube.parse(row('fake', '1:00:00'), work), isEmpty);
    expect(
        VarietyYouTube.parse(
            row(VarietyYouTube.channels.keys.first, '1:00'), work),
        isEmpty);
    expect(
        VarietyYouTube.parse(
                row(VarietyYouTube.channels.keys.first, '1:00:00'), work)
            .length,
        1);
  });
}
