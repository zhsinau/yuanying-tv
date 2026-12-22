import 'dart:io';
import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';
import 'package:flauncher/playback/playback_diagnostic.dart';
import 'package:flauncher/playback/fault_evidence_relay.dart';
import '../support/wait.dart';

void main() {
  test(
      'diagnostic ring bounds bytes and excludes credentials URLs filenames and raw errors',
      () async {
    final root = await Directory.systemTemp.createTemp('diagnostic-ring-');
    final d =
        PlaybackDiagnostic(Future.value(root), segmentBytes: 512, segments: 4);
    try {
      for (var i = 0; i < 100; i++)
        d.record('range_end', {
          'request': i,
          'sent': 512,
          'reason': 'COMPLETE',
          'cookie': 'secret',
          'token': 'secret',
          'url': 'https://secret',
          'kind': 'Socket: https://secret',
          'filename': 'private.mp4'
        });
      await d.flush();
      final files =
          await root.list().where((e) => e is File).cast<File>().toList();
      expect(files.length, lessThanOrEqualTo(4));
      var sum = 0;
      for (final f in files) {
        sum += await f.length();
        final text = await f.readAsString();
        expect(text, isNot(contains('secret')));
        expect(text, isNot(contains('private')));
        for (final row in text.trim().split('\n'))
          expect(jsonDecode(row), contains('event'));
      }
      expect(sum, lessThanOrEqualTo(2048));
    } finally {
      await d.close();
      await deleteWhenReleased(root);
    }
  });

  test('startup and native result observations remain bounded sanitized and explicitly unobservable',() async {
    final root=await Directory.systemTemp.createTemp('startup-diagnostic-');
    final d=PlaybackDiagnostic(Future.value(root));
    try {
      d.record('native_activity_return',{'session':'abc','nativeTimeMs':1234,'resultCode':0,'cookie':'secret','url':'https://secret'});
      d.record('player_startup_summary',{'session':'abc','reason':'UNKNOWN','firstMediaRequested':true,'firstLocalByteDelivered':false,'playerStateObservable':false,'firstMediaWaitMs':1200});
      await d.close();
      final raw=await File('${root.path}/playback-0.jsonl').readAsString();
      final rows=raw.trim().split('\n').map((l)=>jsonDecode(l) as Map).toList();
      expect(rows.first['nativeTimeMs'],1234);expect(rows.first['resultCode'],0);
      expect(rows.last['playerStateObservable'],false);expect(rows.last.containsKey('readyObserved'),false);
      expect(raw, isNot(contains('secret')));
    } finally { await d.close();await deleteWhenReleased(root); }
  });
  test('diagnostic queue bounded and directory failure never escapes',
      () async {
    final d = PlaybackDiagnostic(Future<Directory>.error(
        FileSystemException('private credential message')));
    for (var i = 0; i < 1000; i++) d.record('cache_hit', {'block': i});
    // AUTO mode aggregates cache_hit in the native relay instead of this queue.
    expect(d.dropped, FaultEvidenceRelay.compiledEnabled ? 0 : 744);
    await d.flush();
    await d.close();
  });
  test('stable diagnostic identity is irreversibly hashed not original fid',
      () {
    expect(PlaybackDiagnostic.identity('share/private/fid'), hasLength(24));
    expect(PlaybackDiagnostic.identity('share/private/fid'),
        isNot(contains('private')));
  });
}
