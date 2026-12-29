// Lists the WCUE LED Boxes and Nodes on the network (UDP 21330 and mDNS), as
// CONNECT does: dart run tool/find_boxes.dart

import 'dart:io';

import 'package:wcue_app/proto/discovery.dart';

Future<void> main() async {
  var n = 0;
  await for (final b in discoverBoxes()) {
    stdout.writeln('${b.role.padRight(5)} ${b.name.padRight(24)} ${b.address.padRight(22)} ${b.fw}');
    n++;
  }
  if (n == 0) stdout.writeln('nothing answered');
}
