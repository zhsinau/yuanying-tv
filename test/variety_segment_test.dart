import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';
import 'package:flauncher/playback/variety_catalogue.dart';
import 'package:flauncher/playback/smart_preparation.dart';

void main() {
  const title = '2026腾讯视频星光大赏';
  List k(String n) => jsonDecode(VarietyEpisode.parse(n, title: title).key) as List;

  test('named segments of one day stay apart, the titled one is the main programme', () {
    expect(k('2026.12.20_星光大赏（上）_4K_50fps.mp4'), ['variety', '2026-12-20', null, '上', null]);
    expect(k('2026.12.20_红毯（上）_4K_50fps.mp4'), ['variety', '2026-12-20', null, '上', '红毯']);
    expect(k('2026.12.20_嘉宾直拍C（中）_4K_60fps.mp4'), ['variety', '2026-12-20', null, '中', '嘉宾直拍C']);
    expect(k('2026.12.20_星光休闲区（下）_4K_60fps.mp4'), ['variety', '2026-12-20', null, '下', '星光休闲区']);
    expect(VarietyEpisode.parse('2026.12.20_红毯（上）_4K_50fps.mp4', title: title).category, '红毯');
  });

  test('plain parts and issues are unchanged', () {
    expect(k('2026.10.29-第3期下.mp4'), ['variety', null, '3', '下', null]);
    expect(k('第3期（上）.mp4'), ['variety', null, '3', '上', null]);
    expect(k('2026.10.22-第1期.mp4'), ['variety', null, '1', null, null]);
  });

  test('沉浸版, 抢鲜版 and 真心话 are listed apart from the main issue', () {
    expect(k('2026.10.23-抢鲜版第1期.mp4')[4], '抢鲜');
    expect(k('沉浸版第1期：许飞厉娜十五年不联系.mp4')[4], '沉浸版');
    expect(k('2026.12.15-真心话第1期：许飞丨我找到了答案.zip')[4], '真心话');
  });

  test('a prepared copy measured below its folder claim can be upgraded', () {
    const zip = SmartCandidate(source: 'a', file: 'z', slot: 's',
        label: '后会友期 4K HDR 高码率/2026.10.22-第1期.zip', bytes: 1800000000,
        zip: true, state: EvidenceState.verified);
    const measured = SmartCandidate(source: 'a', file: 'z', slot: 's',
        label: '后会友期 4K HDR 高码率/2026.10.22-第1期.zip', bytes: 1800000000,
        width: 1920, zip: true, state: EvidenceState.verified);
    const real = SmartCandidate(source: 'b', file: 'r', slot: 's',
        label: '后会油漆/2026.10.22-第一期-4K SDR.mkv', bytes: 7600000000,
        width: 3840, seconds: 6836, state: EvidenceState.verified);
    expect(SmartSelector.select([zip, real]).values.single.selected.file, 'z');
    expect(SmartSelector.select([zip, real], existing: {'s': measured}).values.single.selected.file, 'r');
  });

  test('mirrors of a measured upload share its measured width', () {
    const label = '后会友期 4K HDR 高码率/2026.10.22-第1期.zip';
    const measured = SmartCandidate(source: 'a', file: 'z', slot: 's', label: label,
        bytes: 1800000000, width: 1920, zip: true, state: EvidenceState.verified);
    const mirror = SmartCandidate(source: 'c', file: 'm', slot: 's', label: label,
        bytes: 1800000000, zip: true, state: EvidenceState.verified);
    const real = SmartCandidate(source: 'b', file: 'r', slot: 's',
        label: '后会油漆/2026.10.22-第一期-4K SDR.mkv', bytes: 7600000000,
        width: 3840, seconds: 6836, state: EvidenceState.verified);
    expect(SmartSelector.select([measured, mirror, real], existing: {'s': measured})
        .values.single.selected.file, 'r');
    // Persisted rows carry the measurement even before the copy's media is loaded.
    expect(SmartSelector.select([measured, mirror, real]).values.single.selected.file, 'r');
  });
}
