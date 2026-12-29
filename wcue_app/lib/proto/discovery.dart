// discovery.dart -- finding WCUE LED Boxes on the network (WCUE_PROTOCOL.md 2,
// R2c): a UDP broadcast "WCUE?" to port 21330 (every box and node answers
// with one JSON line) and mDNS (_wcue._tcp); "DLED?" and _dled._tcp for
// those of 2.1.6 and before. Not on the web: there the page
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
