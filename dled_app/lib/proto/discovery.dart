// discovery.dart -- finding DLED Boxes on the network (DLED2_PROTOCOL.md 2,
// R2c): a UDP broadcast "DLED?" to port 21330 (every box and node answers
// with one JSON line) and mDNS (_dled._tcp). Not on the web: there the page
// comes from the box itself.

export 'discovery_stub.dart' if (dart.library.io) 'discovery_io.dart';

/// One box or node that answered.
class FoundBox {
  final String name, host, fw, role;
  final int port;
  const FoundBox(this.name, this.host, this.port, this.fw, this.role);

  /// What CONNECT connects to.
  String get address => port == 80 ? host : '$host:$port';
}
