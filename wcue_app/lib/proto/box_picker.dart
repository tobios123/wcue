// box_picker.dart -- Android 17's own picker for the box (R2d): the system
// lists the WCUE LED Boxes it finds over mDNS (_dled._tcp, role=box); the user
// picks one and the app gets its address without the local network
// permission. Native side: MainActivity.kt, channel "wcue/nsd".

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'discovery.dart';

const _channel = MethodChannel('wcue/nsd');

/// True on Android 17 (API 37) and later.
Future<bool> canPickBox() async {
  if (kIsWeb || defaultTargetPlatform != TargetPlatform.android) return false;
  try {
    return await _channel.invokeMethod<bool>('canPick') ?? false;
  } catch (_) {
    return false;
  }
}

/// Android 17 and later: may the app reach the local network (a typed
/// address, FIND)? With [ask] the system asks the user when it may (once
/// or twice; after that only Android's settings change it). True elsewhere.
Future<bool> localNetworkAllowed({bool ask = true}) async {
  if (kIsWeb || defaultTargetPlatform != TargetPlatform.android) return true;
  try {
    return await _channel.invokeMethod<bool>('localNetwork', {'ask': ask}) ?? true;
  } catch (_) {
    return true;
  }
}

/// Shows the system picker; the box picked, or null (cancelled, none found).
Future<FoundBox?> pickBox() async {
  try {
    final m = await _channel.invokeMapMethod<String, dynamic>('pick');
    if (m == null || '${m['host'] ?? ''}'.isEmpty) return null;
    return FoundBox('${m['name'] ?? 'WCUE LED Box'}', '${m['host']}', (m['port'] as num?)?.toInt() ?? 80, '${m['fw'] ?? ''}', 'box');
  } catch (_) {
    return null;
  }
}
