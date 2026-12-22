import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/services.dart';

class _RealHttp extends HttpOverrides {}

/// Stands in for the Android side of the `ltv/playback` channel: the account
/// cookie, and the first real 4096 bytes of the file, which a build with the
/// embedded player asks the platform to read.
Future<Object?> fakePlaybackPlatform(MethodCall call, {String account = 'PCfixture'}) async {
  if (call.method == 'readQuarkCookies') return ['__pus=$account; Domain=.quark.cn; Path=/'];
  if (call.method != 'verifyMedia') return null;
  final args = call.arguments as Map;
  final client = HttpOverrides.runWithHttpOverrides(HttpClient.new, _RealHttp())
    ..badCertificateCallback = (_, host, __) => host == '127.0.0.1';
  try {
    final request = await client.getUrl(Uri.parse(args['url'] as String));
    request.headers.set('Range', 'bytes=0-4095');
    final bytes = BytesBuilder();
    await (await request.close()).forEach(bytes.add);
    return {'requestId': args['requestId'], 'identity': args['identity'],
      'size': args['size'], 'prefix': bytes.takeBytes()};
  } finally {
    client.close(force: true);
  }
}
