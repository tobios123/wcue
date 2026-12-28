// The Windows app updates itself from the GitHub releases, as the box does
// (firmware/dled_box/README.md "Updates from GitHub"): a few seconds after a
// start it looks for a newer full release, gets it in the background and
// unpacks it next to itself (folder "update"); the next start of the app
// puts it in place (windows/runner/app_swap.cpp), and goes back to the
// version before when the new one doesn't get to its first screen. Set in
// OPTIONS > INTERFACE. Only in a release's build (WCUE_VERSION).

import 'package:flutter/foundation.dart';

export 'app_update_stub.dart' if (dart.library.ffi) 'app_update_io.dart';

class AppUpdateState {
  final bool on;

  /// "", "checking", "loading", "ready", "current", "refused", "folder"
  /// (can't write in the app's folder), "error"
  final String state;
  final String version; // the release [state] is about
  const AppUpdateState(this.on, this.state, [this.version = '']);
}

/// null: this app has no updates by itself (web, Android, a build made by hand).
final appUpdate = ValueNotifier<AppUpdateState?>(null);
