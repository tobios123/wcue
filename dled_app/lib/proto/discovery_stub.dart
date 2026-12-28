// The web: no discovery (the page is served by the box).

import 'discovery.dart';

bool get canDiscover => false;

Stream<FoundBox> discoverBoxes({Duration time = const Duration(seconds: 3)}) => const Stream.empty();
