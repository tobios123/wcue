// A release of the Windows or the Android app, as firmware/wcue_box/tools/release_publish.py
// signs it, in the same form as the box's (firmware/wcue_box/lib/release):
// the first line is the signature (base64, ECDSA P-256 over SHA-256, DER),
// the rest is the manifest (JSON), signed byte for byte:
//
//   {"product":"wcue-windows","channel":"stable","version":"2.1.4",
//    "zip":{"file":"wcue-led-windows.zip","size":14910469,"sha256":"<64 hex>"}}
//
// Android: "wcue-android", with "apk" for "zip".

import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:pointycastle/asn1.dart';
import 'package:pointycastle/ecc/api.dart';
import 'package:pointycastle/ecc/curves/secp256r1.dart';
import 'package:pointycastle/signers/ecdsa_signer.dart';
import 'package:pointycastle/api.dart' show PublicKeyParameter;

const kAppProduct = 'wcue-windows';
const kAndroidProduct = 'wcue-android';
const kMaxAppRelease = 4 * 1024;
const kMaxAppZip = 200 * 1024 * 1024;

class AppRelease {
  final String version, file, sha256;
  final int size;
  const AppRelease({required this.version, required this.file, required this.size, required this.sha256});
}

/// Reads a release file; throws [FormatException] when it is not a full
/// release of this app, signed with [key] (base64 SubjectPublicKeyInfo).
/// The signature comes first: nothing of an unsigned file is looked at.
AppRelease readAppRelease(Uint8List raw, String key, {String product = kAppProduct}) {
  final kind = product == kAndroidProduct ? 'apk' : 'zip';
  final nl = raw.indexOf(10);
  if (raw.length > kMaxAppRelease || nl < 1) throw const FormatException('format');
  final body = Uint8List.sublistView(raw, nl + 1);
  final bool good;
  try {
    good = _verify(key, body, base64.decode(ascii.decode(raw.sublist(0, nl)).trim()));
  } catch (_) {
    throw const FormatException('signature');
  }
  if (!good) throw const FormatException('signature');
  final m = jsonDecode(utf8.decode(body));
  final z = m is Map ? m[kind] : null;
  if (m is! Map || m['product'] != product || m['channel'] != 'stable') throw const FormatException('product');
  final v = '${m['version']}';
  if (!RegExp(r'^\d{1,5}\.\d{1,5}\.\d{1,5}$').hasMatch(v)) throw const FormatException('version');
  if (z is! Map) throw FormatException(kind);
  final file = z['file'], size = z['size'], sha = z['sha256'];
  if (file is! String ||
      !RegExp('^[\\w-]+\\.$kind\$').hasMatch(file) ||
      size is! int ||
      size < 1 ||
      size > kMaxAppZip ||
      sha is! String ||
      !RegExp(r'^[0-9a-f]{64}$').hasMatch(sha)) {
    throw FormatException(kind);
  }
  return AppRelease(version: v, file: file, size: size, sha256: sha);
}

bool _verify(String key, Uint8List data, Uint8List sig) {
  final curve = ECCurve_secp256r1();
  final spki = ASN1Parser(base64.decode(key)).nextObject() as ASN1Sequence;
  final bits = (spki.elements![1] as ASN1BitString).stringValues!;
  final point = curve.curve.decodePoint(bits);
  final rs = (ASN1Parser(sig).nextObject() as ASN1Sequence).elements!;
  if (point == null || rs.length != 2) return false;
  return (ECDSASigner()..init(false, PublicKeyParameter<ECPublicKey>(ECPublicKey(point, curve)))).verifySignature(
      Uint8List.fromList(sha256.convert(data).bytes),
      ECSignature((rs[0] as ASN1Integer).integer!, (rs[1] as ASN1Integer).integer!));
}

/// Whether [offered] ("2.1.4") is newer than [running] ("2.1.3", or a test
/// build "2.1.4-test.9", which is older than 2.1.4).
bool newerVersion(String offered, String running) {
  final a = _numbers(offered), b = _numbers(running);
  if (a == null || b == null) return false;
  for (var i = 0; i < 3; i++) {
    if (a[i] != b[i]) return a[i] > b[i];
  }
  return !offered.contains('-') && running.contains('-');
}

List<int>? _numbers(String v) {
  final m = RegExp(r'^(\d{1,5})\.(\d{1,5})\.(\d{1,5})(-|$)').firstMatch(v);
  return m == null ? null : [for (var i = 1; i < 4; i++) int.parse(m[i]!)];
}
