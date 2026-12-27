import 'dart:async';
import 'dart:io';

/// Waiting for a connection or an answer with a limit. A plain `timeout` only
/// stops waiting: the request keeps its connection, and an answer nobody reads
/// keeps it for good. With two connections per site, two such requests (the TV
/// was too busy for ten seconds, or the network was) left every later request
/// to that site waiting until the app was restarted.
Future<HttpClientRequest> openWithin(HttpClient client, Uri uri, Duration limit) async {
  final opening = client.getUrl(uri);
  try {
    return await opening.timeout(limit);
  } on TimeoutException {
    unawaited(opening.then((r) => r.abort(), onError: (Object _) {}));
    rethrow;
  }
}

Future<HttpClientResponse> answerWithin(HttpClientRequest request, Duration limit) async {
  final answer = request.close();
  try {
    return await answer.timeout(limit);
  } on TimeoutException {
    // Cancelling an unread answer closes its connection.
    unawaited(answer.then((r) => r.listen(null, onError: (Object _) {}).cancel(), onError: (Object _) {}));
    request.abort();
    rethrow;
  }
}
