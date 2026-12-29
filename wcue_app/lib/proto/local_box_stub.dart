// local_box_stub.dart -- the web: no built-in box (local_box.dart).

import 'box_client.dart';

bool get localBoxAvailable => false;

Future<BoxLink> openLocalBox({String? folder}) => Future.error(UnsupportedError('no built-in box on the web'));

Future<(int, String)> callLocalApi(String method, String path, [String? body]) async => (503, '');
