// The Windows app updates itself from the GitHub releases, as the box does
// (firmware/dled_box/README.md "Updates from GitHub"): a few seconds after a
// start it looks for a newer full release, gets it in the background and
// unpacks it next to itself (folder "update"); the next start of the app
// puts it in place (windows/runner/app_swap.cpp), and goes back to the
// version before when the new one doesn't get to its first screen. Set in
// OPTIONS > INTERFACE. Only in a release's build (WCUE_VERSION).
//
// The Android app can't replace itself: it only looks, and PLAYBACK's top bar
// (in the logo's place, so no button moves) says that there is a new version.
// A tap there gets it and hands it to Android, which asks the user to install
// it; it has to be signed with the same key as the app, and keeps its settings.

import 'package:flutter/foundation.dart';

export 'app_update_stub.dart' if (dart.library.ffi) 'app_update_io.dart';

class AppUpdateState {
  final bool on;

  /// "", "checking", "loading", "ready", "current", "refused", "folder"
  /// (can't write in the app's folder), "error". Android: "new" (a tap gets
  /// it), "loading", "install" (it is here, a tap installs it), "broken" (the
  /// download failed), "denied" (Android didn't install it)
  final String state;
  final String version; // the release [state] is about
  final int percent; // of "loading" (Android)
  const AppUpdateState(this.on, this.state, [this.version = '', this.percent = 0]);

  /// What the button for it says (Android); null: nothing to do.
  String? get button => !on
      ? null
      : switch (state) {
          'new' => 'NEW VERSION $version',
          'loading' => 'GETTING $version  $percent%',
          'install' => 'INSTALL $version',
          'broken' => 'FAILED, TRY AGAIN',
          'denied' => 'NOT INSTALLED, TRY AGAIN',
          _ => null,
        };
}

/// null: this app has no updates by itself (web, a build made by hand).
final appUpdate = ValueNotifier<AppUpdateState?>(null);
