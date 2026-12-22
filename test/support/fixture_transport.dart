import 'package:flauncher/models/content_item.dart';
import 'package:flauncher/playback/pansou.dart';
import 'package:flauncher/playback/pooled_transport.dart';

class FixtureTransport extends PooledJsonTransport {
  final calls = <Map<String, dynamic>>[];
  final Future<Map<String, dynamic>> Function(int) answer;
  FixtureTransport(this.answer);
  @override
  Future<Map<String, dynamic>> request(Uri uri,
      {Map<String, dynamic>? body,
      Map<String, String> headers = const {},
      Cancellation? cancellation,
      void Function(List<String>)? cookies}) async {
    cancellation?.check();
    calls.add({'host': uri.host, 'path': uri.path, 'query': uri.queryParameters, 'body': body});
    final result = await answer(calls.length);
    cancellation?.check();
    return result;
  }
}

final target =
    ContentItem(id: 'test', title: '太阳雨', kind: 'tv', isTv: true, overview: '', date: '2026');
