import 'dart:io';

import 'package:flauncher/playback/discovery_storage.dart';
import 'package:flauncher/playback/manual_video_proof.dart';
import 'package:flauncher/playback/resource.dart';

const loopbackCert = 'test/fixtures/loopback_tls/test_cert.pem';
const loopbackKey = 'test/fixtures/loopback_tls/test_key.pem';

/// Ten episodes, 05 to 08 of them named .mp3 although they are videos, and a
/// store holding the records an old version wrote for those four: no embedded
/// identity, and no modification time.
Future<(Directory, List<ShareFile>)> legacyProofStore() async {
  final root = await Directory.systemTemp.createTemp('legacy-proof-');
  final disk = ResourceDiscoveryStorage(directory: () async => root);
  const share = ShareCandidate(shareId: 'proofFixture', name: 'PC test series');
  final files = [
    for (var n = 1; n <= 10; n++)
      ShareFile(share: share, id: 'fid-$n', parentId: 'directory',
          name: '${'$n'.padLeft(2, '0')}.${n >= 5 && n <= 8 ? 'mp3' : 'mkv'}',
          size: 9000, modified: DateTime.fromMillisecondsSinceEpoch(1791748305530 + n),
          path: '/PC test series/$n')
  ];
  for (final f in files.where((f) => f.name.endsWith('.mp3'))) {
    await disk.write(manualVideoKey(f), {
      'size': f.size, 'name': f.name, 'parent': f.parentId,
      'modified': null, 'container': 'MP4'});
  }
  return (root, files);
}
