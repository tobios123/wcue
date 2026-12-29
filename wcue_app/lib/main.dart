// WCUE LED (2.x): the app for the WCUE LED Box (WCUE_REQUIREMENTS.md). Browser
// (served by the box), Android and Windows; the look is DLED Classic's
// (packages/wcue_ui). The box speaks the WCUE LED protocol (WCUE_PROTOCOL.md).

import 'package:wcue_ui/design_scale.dart';
import 'package:wcue_ui/app_button.dart';
import 'package:wcue_ui/dialogs.dart';
import 'package:wcue_ui/wcue_logo.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'proto/app_library.dart';
import 'proto/app_update.dart';
import 'proto/box_client.dart';
import 'proto/box_session.dart';
import 'proto/button_look.dart';
import 'proto/end_user_mode.dart';
import 'proto/fullscreen.dart';
import 'proto/lib_sync.dart';
import 'proto/local_box.dart';
import 'screens/connect_screen.dart';
import 'screens/options_screen.dart';
import 'screens/playback_screen.dart';

// Windows and Android start on THIS DEVICE (the box built into the app, a
// show is made without a box) and go to the box used last when it answers
// (box_session.dart). Windows: `wcue_led.exe --box wcue.local` connects
// to that box at once (a desktop shortcut per box; and for tests).
void main(List<String> args) {
  WidgetsFlutterBinding.ensureInitialized();
  logoWcue = true;
  // the open fixture library's sources (assets/library/OPEN_LIBRARY.md), in
  // the app's licence page as Flutter lists every package's
  LicenseRegistry.addLicense(() async* {
    for (final (pkg, file) in [
      ('QLC+ fixture definitions', 'LICENSE-QLCPLUS-APACHE-2.0.txt'),
      ('Open Fixture Library', 'LICENSE-OFL-MIT.txt'),
    ]) {
      yield LicenseEntryWithLineBreaks([pkg], await rootBundle.loadString('assets/library/$file'));
    }
  });
  final i = args.indexOf('--box');
  // out of the END USER mode without the PIN (end_user_mode.dart)
  loadEndUserMode(
      developer: args.contains('--developer') || kIsWeb && Uri.base.queryParameters.containsKey('developer'));
  runApp(WcueApp(client: BoxClient(), box: i >= 0 && i + 1 < args.length ? args[i + 1] : null));
}

class WcueApp extends StatefulWidget {
  final BoxClient client;
  final String? box;  // --box: connect to this one at the start
  const WcueApp({super.key, required this.client, this.box});

  @override
  State<WcueApp> createState() => _WcueAppState();
}

class _WcueAppState extends State<WcueApp> {
  // the app's own fixture library, kept in step with each box's
  late final LibSync _libSync = LibSync(widget.client, AppLibrary.instance);
  late final BoxSession _session = BoxSession.instance = BoxSession(widget.client);

  @override
  void initState() {
    super.initState();
    AppLibrary.instance.load();
    loadButtonLook();
    startAppUpdate();
    _libSync;
    if (localBoxAvailable) {
      _session.start(box: widget.box);
    } else if (widget.box != null) {
      widget.client.connect(widget.box!);
    }
    widget.client.addListener(() {
      final st = widget.client.state;
      topBarIdentify.value = st.get('live/identify') == true;
      // a node that a matrix uses, offline
      topBarNodeOffline.value = st.obj('matrices').values.any((m) =>
          m is Map && '${m['node'] ?? ''}'.isNotEmpty && st.get('nodes/${m['node']}/online') != true);
      final c = widget.client;
      topBarLink.value = !c.connected
          ? TopBarLink.connecting
          : c.isLocal
              ? TopBarLink.device
              : TopBarLink.box;
    });
    // the dot on every page: OPTIONS > CONNECTION (the web app: BOX & NODES)
    topBarDotTap = _openConnection;
    topBarLogoTap = toggleFullscreen;
    // Served by the box itself: talk to that box at once (no CONNECT page).
    if (kIsWeb && (Uri.base.scheme == 'http' || Uri.base.scheme == 'https') && Uri.base.host.isNotEmpty) {
      final local = Uri.base.host == 'localhost' || Uri.base.host == '127.0.0.1';
      if (!local) widget.client.connect(Uri.base.hasPort ? '${Uri.base.host}:${Uri.base.port}' : Uri.base.host);
    }
  }

  final _nav = GlobalKey<NavigatorState>();

  Future<void> _openConnection() async {
    if (endUserMode.value) return; // no OPTIONS there
    final c = widget.client;
    final nav = _nav.currentState;
    if (nav == null || c.box.isEmpty && !localBoxAvailable) return;
    if (!c.unlocked) {
      // as OPTIONS on PLAYBACK: the box's PIN first (R118)
      String? pin;
      await showDialog<void>(
          context: nav.context, builder: (_) => NameDialog(title: 'ENTER PIN', initial: '', onOk: (v) => pin = v));
      if (pin == null || !await c.unlock(pin!)) return;
    }
    nav.push(MaterialPageRoute(builder: (_) => OptionsScreen(client: c, tab: localBoxAvailable ? 'conn' : 'box')));
  }

  @override
  void dispose() {
    topBarDotTap = null;
    topBarLogoTap = null;
    _libSync.dispose();
    _session.dispose();
    widget.client.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => MaterialApp(
        navigatorKey: _nav,
        title: 'WCUE LED',
        debugShowCheckedModeBanner: false,
        theme: ThemeData(
          colorScheme: ColorScheme.fromSeed(seedColor: const Color(0xFF1A1A2E), brightness: Brightness.dark),
          fontFamily: 'DejaVuSans',
          useMaterial3: true,
        ),
        builder: (context, child) => DesignScale(child: child!),
        home: ListenableBuilder(
          listenable: widget.client,
          // PLAYBACK; the web app: CONNECT until a box answered (Windows
          // and Android always have THIS DEVICE)
          builder: (context, _) => !localBoxAvailable && widget.client.box.isEmpty
              ? ConnectScreen(client: widget.client)
              : PlaybackScreen(client: widget.client),
        ),
      );
}
