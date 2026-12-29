// Windows / Android: UDP broadcast (port 21330) and mDNS (_wcue._tcp, _dled._tcp).

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:multicast_dns/multicast_dns.dart';

import 'discovery.dart';

bool get canDiscover => true;

const kDiscoveryPort = 21330;

/// The boxes and nodes that answer within [time]; each once.
Stream<FoundBox> discoverBoxes({Duration time = const Duration(seconds: 3)}) {
  final out = StreamController<FoundBox>();
  final seen = <String>{};
  void add(FoundBox b) {
    if (seen.add('${b.host}:${b.port}') && !out.isClosed) out.add(b);
  }

  var pending = 3;
  void done() {
    if (--pending == 0 && !out.isClosed) out.close();
  }

  _udp(time, add).whenComplete(done);
  _mdns('_wcue._tcp.local', time, add).whenComplete(done);
  _mdns('_dled._tcp.local', time, add).whenComplete(done);  // until 2.1.6
  return out.stream;
}

Future<void> _udp(Duration time, void Function(FoundBox) add) async {
  RawDatagramSocket? s;
  try {
    s = await RawDatagramSocket.bind(InternetAddress.anyIPv4, 0);
    s.broadcastEnabled = true;
    final sock = s;
    sock.listen((e) {
      if (e != RawSocketEvent.read) return;
      final d = sock.receive();
      if (d == null) return;
      try {
        final j = jsonDecode(utf8.decode(d.data));
        if (j is Map && (j['wcue'] ?? j['dled']) != null) {
          add(FoundBox('${j['name'] ?? 'WCUE LED Box'}', '${j['ip'] ?? d.address.address}', (j['port'] as num?)?.toInt() ?? 80,
              '${j['fw'] ?? ''}', '${j['role'] ?? 'box'}'));
        }
      } catch (_) {}
    }, onError: (_) {});  // a send refused (no local network permission)
    // "DLED?": boxes and nodes of 2.1.6 and before know only that
    final asks = [utf8.encode('WCUE?'), utf8.encode('DLED?')];
    for (var i = 0; i < 3; i++) {  // a few times: UDP may lose one
      for (final ask in asks) {
        sock.send(ask, InternetAddress('255.255.255.255'), kDiscoveryPort);
      }
      await Future<void>.delayed(time ~/ 3);
    }
  } catch (_) {
    // no network
  } finally {
    s?.close();
  }
}

Future<void> _mdns(String service, Duration time, void Function(FoundBox) add) async {
  final client = MDnsClient(rawDatagramSocketFactory: (dynamic host, int port, {bool reuseAddress = true, bool reusePort = false, int ttl = 1}) =>
      RawDatagramSocket.bind(host, port, reuseAddress: reuseAddress, reusePort: false, ttl: ttl));
  try {
    await client.start(onError: (_) {});
    final end = DateTime.now().add(time);
    await for (final ptr in client
        .lookup<PtrResourceRecord>(ResourceRecordQuery.serverPointer(service))
        .timeout(time, onTimeout: (s) => s.close())) {
      await for (final srv in client.lookup<SrvResourceRecord>(ResourceRecordQuery.service(ptr.domainName))) {
        var role = 'box', name = ptr.domainName.split('.').first, fw = '';
        await for (final txt in client.lookup<TxtResourceRecord>(ResourceRecordQuery.text(ptr.domainName))) {
          for (final line in txt.text.split('\n')) {
            final kv = line.split('=');
            if (kv.length != 2) continue;
            if (kv[0] == 'role') role = kv[1];
            if (kv[0] == 'name') name = kv[1];
            if (kv[0] == 'fw') fw = kv[1];
          }
        }
        await for (final ip in client.lookup<IPAddressResourceRecord>(ResourceRecordQuery.addressIPv4(srv.target))) {
          add(FoundBox(name, ip.address.address, srv.port, fw, role));
        }
      }
      if (DateTime.now().isAfter(end)) break;
    }
  } catch (_) {
    // mDNS not possible here (port in use, no multicast): UDP still works
  } finally {
    client.stop();
  }
}
