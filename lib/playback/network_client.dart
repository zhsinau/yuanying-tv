import 'dart:io';

/// TV networks may advertise AAAA records without providing an IPv6 route.
/// Use ordinary system DNS and IPv4; HTTPS hostname verification stays intact.
HttpClient playbackHttpClient() => HttpClient()
  ..connectionFactory = (uri, proxyHost, proxyPort) async {
    final host = proxyHost ?? uri.host;
    final literal = InternetAddress.tryParse(host);
    final addresses = literal != null
        ? [literal]
        : await InternetAddress.lookup(host, type: InternetAddressType.IPv4);
    if (addresses.isEmpty) throw SocketException('No IPv4 address', address: literal);
    final task = await Socket.startConnect(addresses.first,
        proxyPort ?? (uri.hasPort ? uri.port : uri.scheme == 'https' ? 443 : 80));
    if (uri.scheme != 'https' || proxyHost != null) return task;
    Socket? active;
    var cancelled = false;
    final secured = task.socket.then<Socket>((socket) async {
      active = socket;
      if (cancelled) { socket.destroy(); throw const SocketException('Connection cancelled'); }
      final tls = await SecureSocket.secure(socket, host: uri.host);
      active = tls;
      if (cancelled) { tls.destroy(); throw const SocketException('Connection cancelled'); }
      return tls;
    });
    return ConnectionTask.fromSocket(secured, () {
      cancelled = true;
      task.cancel();
      active?.destroy();
    });
  };
