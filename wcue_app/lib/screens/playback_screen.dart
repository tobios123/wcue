// PLAYBACK (WCUE_UX_FLOW.md 2.6, mockup 1.2): Classic's page, on the WCUE LED
// protocol. Tiles and fader strips are the shared ones (wcue_ui); pages of
// 64 playbacks with the PAGE strip, BLACKOUT, the master, GO / FLASH / RELEASE.
// EDIT / RENAME / SWAP / PROPS are armed, then a tile: EDIT opens EDIT,
// RENAME names it, SWAP swaps two, PROPS opens its properties (Classic's
// plus SOUND). PATCH and OPTIONS open their pages. END USER (OPTIONS >
// INTERFACE): the same page, with the buttons off that end users don't need.

import 'dart:async';
import 'dart:math' as math;

import 'package:wcue_ui/app_button.dart';
import 'package:wcue_ui/app_theme.dart';
import 'package:wcue_ui/dialogs.dart';
import 'package:wcue_ui/playback_widgets.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../proto/app_update.dart';
import '../proto/box_client.dart';
import '../proto/button_look.dart';
import '../proto/end_user_mode.dart';
import '../proto/knob_curve.dart';
import 'edit_screen.dart';
import 'help_screen.dart';
import 'page_buttons.dart';
import 'options_screen.dart';
import 'patch_screen.dart';

class PlaybackScreen extends StatefulWidget {
  final BoxClient client;
  const PlaybackScreen({super.key, required this.client});

  @override
  State<PlaybackScreen> createState() => _PlaybackScreenState();
}

class _PlaybackScreenState extends State<PlaybackScreen> {
  int _page = 0; // banks of 64
  int _row = 0; // the row of 8 the faders follow
  // The faders' row moves only on purpose, as Classic: a 3-finger swipe
  // (touch), the mouse wheel, or Ctrl + two-finger slide on a touchpad; a tap
  // on a tile does not move it. The wheel does that over the tiles; over a
  // fader or knob it moves that one ([WheelValue]).
  int _pointers = 0;
  double _dragY = 0, _panRows = 0;
  int _dragRow = 0;
  static const _panPerRow = 40.0;

  void _stepRow(int step) {
    final row = (_row + step).clamp(0, 7);
    if (row != _row) setState(() => _row = row);
  }
  bool _releaseArmed = false;
  bool _editArmed = false;
  String? _armed; // rename / swap / props / group
  int _paint = 0; // armed 'group': the colour every tapped tile gets
  int? _swapFrom;
  // the app's own fader / knob positions (0..1), sent to the box as they
  // move; kept only while the finger moves it and [_follow] after, then the
  // box's again (another app or a DMX input may move the same playback)
  final Map<int, double> _fader = {}, _knob = {};
  final Map<(int, int), Timer> _mine = {}; // (playback, 0 fader / 1 knob)
  static const _follow = Duration(milliseconds: 1500);

  /// Playback [pb]'s fader (kind 0) or knob (1) was moved here: show this
  /// app's position until [_follow] after the last move, then the box's.
  void _moved(int pb, int kind) {
    _mine.remove((pb, kind))?.cancel();
    _mine[(pb, kind)] = Timer(_follow, () {
      _mine.remove((pb, kind));
      if (!mounted || c.live[pb] == null) return; // no word from the box: keep this app's
      setState(() => (kind == 0 ? _fader : _knob).remove(pb));
    });
  }

  // the master as this app moves it, as [_fader]
  double? _master;
  Timer? _masterMine;

  void _setMaster(double v) {
    setState(() => _master = v);
    _masterMine?.cancel();
    _masterMine = Timer(_follow, () {
      if (mounted) setState(() => _master = null);
    });
    c.master(v);
  }

  @override
  void initState() {
    super.initState();
    endUserMode.addListener(_onMode);
  }

  // into END USER or out of it: nothing stays armed, no empty page
  void _onMode() => setState(() {
        _releaseArmed = _editArmed = false;
        _armed = null;
        _swapFrom = null;
        if (_page >= usedPages(c.state.obj('playbacks').keys)) _page = 0;
      });

  /// Holding the grey OPTIONS in END USER: back to DEVELOPER, with the box's PIN when it has one. Without
  /// a box there is nothing to check it, and CONNECTION must stay reachable;
  /// PATCH and OPTIONS ask for it once the box is back.
  Future<void> _unlock() async {
    if (c.connected && !await _pinOk()) return;
    endUserMode.value = false;
  }

  @override
  void dispose() {
    endUserMode.removeListener(_onMode);
    _masterMine?.cancel();
    for (final t in _mine.values) {
      t.cancel();
    }
    for (final p in _held.keys.toList()) {
      _flashUp(p); // the page goes away under the finger
    }
    super.dispose();
  }

  BoxClient get c => widget.client;

  /// 1-based playback number of slot [i] (0..63) on the current page.
  int _pb(int i) => _page * 64 + i + 1;

  int get _pages => shownPages('playbacks', usedPages(c.state.obj('playbacks').keys), _page);

  void _tap(int i) {
    final pb = _pb(i);
    switch (_armed) {
      case 'rename':
        setState(() => _armed = null);
        showDialog<void>(
          context: context,
          builder: (_) => NameDialog(
            title: 'RENAME PLAYBACK',
            initial: '${c.state.get('playbacks/$pb/label') ?? ''}',
            onOk: (v) => c.set('playbacks/$pb', {'label': v}),
          ),
        );
        return;
      case 'swap':
        if (_swapFrom == null) {
          setState(() => _swapFrom = pb);
        } else {
          if (_swapFrom != pb) c.send({'t': 'pb', 'pb': _swapFrom, 'do': 'swap', 'with': pb});
          setState(() {
            _swapFrom = null;
            _armed = null;
          });
        }
        return;
      case 'props':
        setState(() => _armed = null);
        showDialog<void>(
            context: context,
            builder: (_) => _PropsDialog(
                client: c,
                pb: pb,
                onTapMore: (g) => setState(() {
                      _paint = g;
                      _armed = 'group';
                    })));
        return;
      case 'group': // PROPS > TAP MORE: this colour on / off the tile, until PROPS is pressed
        final p = c.state.obj('playbacks/$pb');
        if ('${p['label'] ?? ''}'.isEmpty && ((p['cues'] as List?) ?? const []).isEmpty) return;
        final has = (p['group'] as num?)?.toInt() == _paint;
        c.set('playbacks/$pb', {'group': has ? 0 : _paint, 'exclusive': !has});
        return;
    }
    if (_editArmed) {
      setState(() => _editArmed = false);
      Navigator.of(context).push(MaterialPageRoute(builder: (_) => EditScreen(client: c, playback: pb)));
      return;
    }
    if (_releaseArmed) {
      c.send({'t': 'pb', 'pb': pb, 'do': 'release'});
      setState(() => _releaseArmed = false);
    } else if (!_flashMode(i)) {  // a Flash playback went on and off with the press itself
      c.send({'t': 'pb', 'pb': pb, 'do': 'go'});
    }
  }

  /// Long press on a tile (0.8 s, as Classic and the LPU): a running playback
  /// releases, holding (yellow) or fading (green); its cue's fade time fades it
  /// out, none: at once. Not while a mode is armed, nor on an idle or
  /// releasing playback, nor on a Flash playback (it goes off when let go).
  void _hold(int i) {
    if (_armed != null || _editArmed || _releaseArmed || _flashMode(i)) return;
    final pb = _pb(i);
    final live = c.state.obj('live/playbacks/$pb');
    if (live['running'] != true || live['releasing'] == true) return;
    c.send({'t': 'pb', 'pb': pb, 'do': 'release'});
  }

  // Go mode Flash and Solo: on only while the tile is held (as Classic / the LPU)
  bool _flashMode(int i) =>
      _armed == null && !_editArmed && !_releaseArmed && const {'flash', 'solo'}.contains(c.state.get('playbacks/${_pb(i)}/go'));

  void _flash(int i, bool on) => c.send({'t': 'pb', 'pb': _pb(i), 'do': 'flash', 'on': on});

  // The fingers on Flash / Solo tiles: pointer -> playback. The raw pointer,
  // not a tap: a long press or a finger that moves a little ends a tap, and
  // the playback has to stay on for as long as the finger is down.
  final _held = <int, int>{};

  void _flashDown(int pointer, int i) {
    if (c.state.locked || !_flashMode(i)) return;
    final pb = _pb(i), first = !_held.containsValue(pb);
    _held[pointer] = pb;
    if (first) _flash(i, true);
  }

  void _flashUp(int pointer) {
    final pb = _held.remove(pointer);
    if (pb != null && !_held.containsValue(pb)) c.send({'t': 'pb', 'pb': pb, 'do': 'flash', 'on': false});
  }

  Future<bool> _pinOk() async {
    if (c.unlocked) return true;
    String? pin;
    await showDialog<void>(
        context: context, builder: (_) => NameDialog(title: 'ENTER PIN', initial: '', onOk: (v) => pin = v));
    return pin != null && await c.unlock(pin!);
  }

  /// PATCH and OPTIONS: the box's PIN first when it has one (R118).
  Future<void> _guarded(Widget Function() page) async {
    if (!await _pinOk()) return;
    if (mounted) Navigator.of(context).push(MaterialPageRoute(builder: (_) => page()));
  }

  Widget _tile(int i) {
    final pb = _pb(i);
    final p = c.state.obj('playbacks/$pb');
    final live = c.state.obj('live/playbacks/$pb');
    final cues = (p['cues'] as List?) ?? const [];
    final running = live['running'] == true;
    final cue = (live['cue'] as num?)?.toInt() ?? 0;
    final fast = c.live[pb];
    final hasContent = '${p['label'] ?? ''}'.isNotEmpty || cues.isNotEmpty;
    final look = !hasContent
        ? PlaybackLook.empty
        : !running
            ? PlaybackLook.released
            : live['releasing'] == true
                ? PlaybackLook.releasing
                : (fast?.fading ?? false)
                    ? PlaybackLook.fading
                    : PlaybackLook.holding;
    final cueLabel = running && cue >= 1 && cue <= cues.length ? '${(cues[cue - 1] as Map)['label'] ?? ''}' : '';
    return PlaybackTile(
      slot: pb - 1,
      label: '${p['label'] ?? ''}',
      cueLabel: cueLabel,
      cueCount: cues.length,
      cueNumber: cue,
      active: running,
      look: look,
      level: fast != null ? fast.level / 65535 : (_fader[pb] ?? 1),
      speed: fast != null ? fast.speed / 32767 : 0,
      activeRow: i ~/ 8 == _row,
      sound: '${(p['sound'] as Map?)?['listen'] ?? 'off'}' != 'off',
      group: (p['group'] as num?)?.toInt() ?? 0,
      fullColour: fullColourTiles.value,
    );
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: Listenable.merge([c, fullColourTiles, endUserMode, appUpdate]),
        builder: (context, _) {
          final locked = c.state.locked, user = endUserMode.value;
          return Scaffold(
            backgroundColor: AppColors.background,
            body: SafeArea(
              child: Column(children: [
                AppTopBar(
                  connected: c.connected,
                  // Android: a new version of the app (not for the bar's staff)
                  notice: user || appUpdate.value?.button == null
                      ? null
                      : AppButton(appUpdate.value!.button!, width: 126, outline: const Color(0xFF6FD46F), onTap: tapAppUpdate),
                  left: [
                    AppButton('PATCH', onTap: user ? null : () => _guarded(() => PatchScreen(client: c))),
                    GestureDetector(
                      onLongPress: user ? _unlock : null, // the way out of END USER
                      child: AppButton('OPTIONS', onTap: user ? null : () => _guarded(() => OptionsScreen(client: c))),
                    ),
                  ],
                  right: [
                    AppButton('EDIT',
                        lit: _editArmed,
                        onTap: locked || user
                            ? null
                            : () => setState(() {
                                  _editArmed = !_editArmed;
                                  _releaseArmed = false;
                                  _armed = null;
                                })),
                    AppButton('RELEASE',
                        lit: _releaseArmed,
                        onTap: locked
                            ? null
                            : () => setState(() {
                                  _releaseArmed = !_releaseArmed;
                                  _editArmed = false;
                                  _armed = null;
                                }),
                        onLongPress: locked ? null : () => c.send({'t': 'pb', 'do': 'release_all'})),
                    for (final (l, a) in const [('RENAME', 'rename'), ('SWAP', 'swap'), ('PROPS', 'props')])
                      AppButton(l,
                          lit: _armed == a || a == 'props' && _armed == 'group',
                          onTap: locked || user
                              ? null
                              : () => setState(() {
                                    _armed = _armed == a || a == 'props' && _armed == 'group' ? null : a;
                                    _swapFrom = null;
                                    _editArmed = _releaseArmed = false;
                                  })),
                  ],
                ),
                Expanded(
                  child: Listener(
                  onPointerDown: (_) => _pointers++,
                  onPointerUp: (_) => _pointers--,
                  onPointerCancel: (_) => _pointers--,
                  onPointerSignal: (e) {
                    if (e is PointerScrollEvent) _stepRow(e.scrollDelta.dy > 0 ? 1 : (e.scrollDelta.dy < 0 ? -1 : 0));
                  },
                  // a touchpad's two-finger slide comes as pan / zoom, not as a wheel
                  onPointerPanZoomStart: (_) => _panRows = 0,
                  onPointerPanZoomUpdate: (e) {
                    if (!HardwareKeyboard.instance.isControlPressed) return;
                    _panRows += e.localPanDelta.dy;
                    while (_panRows.abs() >= _panPerRow) {
                      _stepRow(_panRows < 0 ? 1 : -1);  // fingers up = next row, as the wheel down
                      _panRows -= _panRows.sign * _panPerRow;
                    }
                  },
                  child: GestureDetector(
                  onVerticalDragStart: (d) {
                    _dragY = d.localPosition.dy;
                    _dragRow = _row;
                  },
                  onVerticalDragUpdate: (d) {
                    if (_pointers < 3) return;  // 3 fingers only
                    // the row follows the fingers: a slide down moves it down
                    final row = (_dragRow + ((d.localPosition.dy - _dragY) / 60).round()).clamp(0, 7);
                    if (row != _row) setState(() => _row = row);
                  },
                  child: Container(
                    color: const Color(0xFF212123),
                    padding: const EdgeInsets.all(1.5),
                    child: Column(children: [
                      for (var r = 0; r < 8; r++)
                        Expanded(
                          child: Row(children: [
                            for (var k = 0; k < 8; k++)
                              Expanded(
                                // a long press of 0.8 s releases (Classic's releaseHold)
                                child: RawGestureDetector(
                                  gestures: {
                                    LongPressGestureRecognizer: GestureRecognizerFactoryWithHandlers<LongPressGestureRecognizer>(
                                        () => LongPressGestureRecognizer(duration: const Duration(milliseconds: 800)),
                                        (g) => g.onLongPress = locked ? null : () => _hold(r * 8 + k)),
                                  },
                                  child: GestureDetector(
                                  onTap: locked ? null : () => _tap(r * 8 + k),
                                  // Go mode Flash: on while the tile is held
                                  child: Listener(
                                    onPointerDown: (e) => _flashDown(e.pointer, r * 8 + k),
                                    onPointerUp: (e) => _flashUp(e.pointer),
                                    onPointerCancel: (e) => _flashUp(e.pointer),
                                    child: _tile(r * 8 + k),
                                  ),
                                ),
                                ),
                              ),
                          ]),
                        ),
                    ]),
                  ),
                  ),
                  ),
                ),
                _PageStrip(
                  page: _page,
                  pages: _pages,
                  blackout: c.state.blackout,
                  // a box from before the master: no icon
                  master: c.state.master == null ? null : _master ?? c.state.master,
                  onMaster: _setMaster,
                  mic: c.state.get('live/mic') == true,
                  user: user,
                  onPage: (p) => setState(() => _page = p),
                  onBlackout: () => c.send({'t': 'blackout', 'on': !c.state.blackout}),
                  onMic: user ? null : () => _guarded(() => OptionsScreen(client: c, tab: 'audio')),
                  onHelp: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => HelpScreen(client: c))),
                ),
                _faders(context),
              ]),
            ),
          );
        },
      );

  Widget _faders(BuildContext context) {
    final h = (MediaQuery.of(context).size.height * 0.33).clamp(200.0, 420.0);
    return Container(
      height: h,
      color: const Color(0xFF0C0C0C),
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(children: [
        for (var k = 0; k < 8; k++)
          Expanded(child: Builder(builder: (context) {
            final pb = _pb(_row * 8 + k);
            final live = c.state.obj('live/playbacks/$pb');
            return FaderStrip(
              wheel: !c.state.locked,
              // the box's level when this app isn't moving the fader (an untouched fader is full)
              faderValue: _fader[pb] ?? (c.live[pb] != null ? c.live[pb]!.level / 65535 : 1),
              // the box's knob when this app isn't turning it (so a touch doesn't jump)
              knobValue: _knob[pb] ?? (c.live[pb] != null ? knobFromLive(c.live[pb]!.speed) : 0.5),
              flashing: live['flashing'] == true,
              isPlaying: live['running'] == true,
              onFaderChanged: (v) {
                setState(() => _fader[pb] = v);
                _moved(pb, 0);
                c.fader(pb, v);
              },
              onKnobChanged: (v) {
                setState(() => _knob[pb] = v);
                _moved(pb, 1);
                c.fader(pb, sendFromKnob(v), kind: 1); // fine around normal speed
              },
              onFlashStart: (_) => c.send({'t': 'pb', 'pb': pb, 'do': 'flash', 'on': true}),
              onFlashEnd: (_) => c.send({'t': 'pb', 'pb': pb, 'do': 'flash', 'on': false}),
            );
          })),
      ]),
    );
  }
}

/// PAGE 1 2 3 + between the grid and the faders, the MIC dot, BLACKOUT and the
/// master. A narrow phone shrinks the PAGE buttons, not the rest
/// (mockup 1.2; the top bar stays exactly Classic's).
class _PageStrip extends StatelessWidget {
  final int page, pages;
  final bool blackout, mic;
  final bool user; // END USER: + is off
  final ValueChanged<int> onPage;
  final VoidCallback onBlackout;
  final double? master; // 0..1; null: the box has none
  final ValueChanged<double> onMaster;
  final VoidCallback? onMic; // the MIC dot: OPTIONS > AUDIO
  final VoidCallback onHelp; // the ?: HELP, in END USER too
  const _PageStrip(
      {required this.page,
      required this.pages,
      required this.blackout,
      this.mic = false,
      this.user = false,
      required this.onPage,
      required this.onBlackout,
      required this.master,
      required this.onMaster,
      this.onMic,
      required this.onHelp});

  @override
  Widget build(BuildContext context) => Container(
        height: 38,
        color: const Color(0xFF212123),
        padding: const EdgeInsets.symmetric(horizontal: 6),
        child: Row(children: [
          Expanded(
            child: FittedBox(
              fit: BoxFit.scaleDown,
              alignment: Alignment.centerLeft,
              child: Row(mainAxisSize: MainAxisSize.min, children: [
                const Padding(
                  padding: EdgeInsets.only(left: 6, right: 8),
                  child: Text('PAGE', style: TextStyle(color: AppColors.header, fontSize: 13)),
                ),
                PageButtons(pages: pages, page: page, onPage: onPage, plus: !user),
              ]),
            ),
          ),
          MouseRegion(
            cursor: SystemMouseCursors.click,
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: onHelp,
              child: const SizedBox(
                width: 40, // a target a finger finds
                height: 38,
                child: Icon(Icons.help_outline, color: AppColors.header, size: 20, semanticLabel: 'HELP'),
              ),
            ),
          ),
          // the box hears sound; a tap: OPTIONS > AUDIO
          MouseRegion(
            cursor: onMic == null ? MouseCursor.defer : SystemMouseCursors.click,
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: onMic,
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 8), // a target a finger finds
                child: Row(mainAxisSize: MainAxisSize.min, children: [
                  Container(
                      width: 8,
                      height: 8,
                      margin: const EdgeInsets.only(right: 4),
                      decoration: BoxDecoration(
                          color: mic ? const Color(0xFF44FF44) : const Color(0xFF555555), shape: BoxShape.circle)),
                  Text('MIC', style: TextStyle(color: mic ? AppColors.text : const Color(0xFF555555), fontSize: 11)),
                ]),
              ),
            ),
          ),
          const SizedBox(width: 4),
          AppButtonGroup(children: [AppButton('BLACKOUT', width: 96, lit: blackout, onTap: onBlackout)]),
          if (master != null) MasterIcon(value: master!, onChanged: onMaster),
        ]),
      );
}

/// The master: a ring with its level in it, 0-100. The mouse wheel over it or
/// a drag up / down moves it, a double tap is 100. Below 100 it is orange, so
/// nobody has to wonder why the light is dim.
class MasterIcon extends StatefulWidget {
  final double value; // 0..1
  final ValueChanged<double> onChanged;
  const MasterIcon({super.key, required this.value, required this.onChanged});

  @override
  State<MasterIcon> createState() => _MasterIconState();
}

class _MasterIconState extends State<MasterIcon> {
  static const travel = 150.0; // pixels of finger travel from 0 to 100, as the knob's
  double _v = 0;

  @override
  Widget build(BuildContext context) {
    final v = widget.value;
    // 0 and 100 only when it is exactly that
    final percent = v <= 0 ? 0 : v >= 1 ? 100 : (v * 100).round().clamp(1, 99);
    final full = percent == 100;
    return Semantics(
      label: 'Master $percent %',
      excludeSemantics: true,
      child: WheelValue(
        value: v,
        onChanged: widget.onChanged,
        child: MouseRegion(
          cursor: SystemMouseCursors.resizeUpDown,
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            dragStartBehavior: DragStartBehavior.down,
            onVerticalDragStart: (_) => _v = widget.value,
            onVerticalDragUpdate: (d) {
              _v = (_v - d.delta.dy / travel).clamp(0.0, 1.0);
              widget.onChanged(_v);
            },
            onDoubleTap: () => widget.onChanged(1),
            child: SizedBox(
              width: 44, // a target a finger finds, as high as the strip
              height: 38,
              child: CustomPaint(
                painter: _MasterPainter(v, full),
                child: Center(
                  child: Text('$percent',
                      textScaler: TextScaler.noScaling, // it has to fit in the ring
                      style: TextStyle(
                          color: full ? AppColors.text : Colors.black,
                          fontSize: full ? 11 : 13,
                          fontWeight: full ? FontWeight.normal : FontWeight.bold)),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _MasterPainter extends CustomPainter {
  final double value;
  final bool full;
  const _MasterPainter(this.value, this.full);

  @override
  void paint(Canvas canvas, Size size) {
    const orange = Color(0xFFFFA030);
    final ring = Rect.fromCircle(center: size.center(Offset.zero), radius: 15.5);
    canvas.drawCircle(ring.center, 12, Paint()..color = full ? const Color(0xFF1C1C1C) : orange);
    final line = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2.5;
    canvas.drawCircle(ring.center, 15.5, line..color = const Color(0xFF454547));
    canvas.drawArc(ring, -math.pi / 2, 2 * math.pi * value, false, line..color = full ? const Color(0xFFB4B4B4) : orange);
  }

  @override
  bool shouldRepaint(_MasterPainter old) => old.value != value || old.full != full;
}

/// Which playbacks turn each other off, in PROPS: none, the exclusive ones of
/// its row of 8 (as Classic and the LPU), or a colour: everything with that
/// colour, on every row and page.
class _GroupPicker extends StatelessWidget {
  static const row = -1;
  final int group; // 0 none, [row], 1-10 a colour
  final ValueChanged<int> onChanged;
  const _GroupPicker({required this.group, required this.onChanged});

  @override
  Widget build(BuildContext context) => Row(mainAxisSize: MainAxisSize.min, children: [
        for (final n in [0, row, for (var i = 1; i <= playbackGroupColours.length; i++) i])
          GestureDetector(
            key: ValueKey('group$n'),
            onTap: () => onChanged(n),
            child: Container(
              width: n <= 0 ? 46 : 28,
              height: 34,
              margin: const EdgeInsets.only(right: 4),
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: playbackGroupColour(n),
                border: Border.all(color: n == group ? Colors.white : dialogLine, width: n == group ? 3 : 1),
                borderRadius: BorderRadius.circular(6),
              ),
              child: n <= 0
                  ? Text(n == 0 ? 'None' : 'Row', style: const TextStyle(color: Colors.white, fontSize: 12))
                  : null,
            ),
          ),
      ]);
}

/// PROPS (mockup 1.3): Classic's playback properties plus SOUND (R15).
class _PropsDialog extends StatefulWidget {
  final BoxClient client;
  final int pb;
  final ValueChanged<int> onTapMore; // Ok, then tap the other playbacks of this colour
  const _PropsDialog({required this.client, required this.pb, required this.onTapMore});

  @override
  State<_PropsDialog> createState() => _PropsDialogState();
}

class _PropsDialogState extends State<_PropsDialog> {
  late final Map<String, dynamic> p = widget.client.state.obj('playbacks/${widget.pb}');
  late String go = '${p['go'] ?? 'go'}', repeat = '${p['repeat'] ?? 'loop'}';
  late bool background = p['background'] == true, start = p['start'] == true;
  late int group = switch ((p['group'] as num?)?.toInt() ?? 0) {
    > 0 && final g => g,
    _ => p['exclusive'] == true ? _GroupPicker.row : 0,
  };
  late double intensity = ((p['intensity'] as num?) ?? 65535) / 65535;
  late double speed = ((p['speed'] as num?) ?? 0) / 32767;
  late final Map<String, dynamic> sound = Map.of(((p['sound'] as Map?) ?? const {}).cast<String, dynamic>());

  // only on while held: never on by itself at the start
  bool get _held => go == 'flash' || go == 'solo';

  void _save() {
    Navigator.pop(context);
    widget.client.set('playbacks/${widget.pb}', {
      'go': go,
      'repeat': repeat,
      'background': background,
      'start': start && !_held,
      // a box from before the groups keeps at least the row
      'exclusive': group != 0,
      'group': group > 0 ? group : 0,
      'intensity': (intensity * 65535).round(),
      'speed': (speed * 32767).round(),
      'sound': sound,
    });
  }

  Widget _seg(String label, List<String> ids, String cur, ValueChanged<String> on, {double w = 76}) => Padding(
        padding: const EdgeInsets.only(bottom: 8),
        child: dialogRow(
            label,
            DialogSegments(
              options: [for (final i in ids) i[0].toUpperCase() + i.substring(1)],
              selected: ids.indexOf(cur).clamp(0, ids.length - 1),
              segmentWidth: w,
              onChanged: (i) => setState(() => on(ids[i])),
            )),
      );

  @override
  Widget build(BuildContext context) {
    final label = '${p['label'] ?? ''}';
    return DialogPanel(
      title: 'PLAYBACK PROPERTIES',
      child: SizedBox(
        width: 560,
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text('${widget.pb} $label', style: dialogText),
          const SizedBox(height: 10),
          _seg('Go mode', const ['go', 'toggle', 'flash', 'solo'], go, (v) => go = v),
          _seg('Repeat', const ['loop', 'bounce', 'random', 'off'], repeat, (v) => repeat = v),
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: Row(children: [
              Expanded(
                child: dialogRow('Background', DialogCheckbox(value: background, onChanged: (v) => setState(() => background = v))),
              ),
              if (!_held)
                Expanded(
                  child: dialogRow(
                      'On at start',
                      DialogCheckbox(
                          key: const ValueKey('onAtStart'), value: start, onChanged: (v) => setState(() => start = v))),
                ),
            ]),
          ),
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: dialogRow('Group', _GroupPicker(group: group, onChanged: (v) => setState(() => group = v))),
          ),
          SizedBox(
            height: 220,  // the faders, and the SOUND rows beside them
            child: Row(children: [
              SizedBox(
                width: 90,
                child: WindowFader(
                    label: 'Intensity',
                    value: (intensity * 100).roundToDouble(),
                    max: 100,
                    onChanged: (v) => setState(() => intensity = v / 100)),
              ),
              const SizedBox(width: 8),
              SizedBox(
                width: 90,
                child: WindowFader(
                    label: 'Speed',
                    value: (speed * 100).roundToDouble(),
                    min: -100,
                    max: 100,
                    onChanged: (v) => setState(() => speed = v / 100)),
              ),
              const SizedBox(width: 16),
              Expanded(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  const Text('SOUND (new)', style: dialogText),
                  const SizedBox(height: 6),
                  _seg('Listen to', const ['off', 'beat', 'level'], '${sound['listen'] ?? 'off'}', (v) => sound['listen'] = v, w: 62),
                  _seg('Band', const ['all', 'bass', 'mid', 'high'], '${sound['band'] ?? 'all'}', (v) => sound['band'] = v, w: 52),
                  _seg('Drives', const ['go', 'fader', 'speed'], '${sound['drives'] ?? 'go'}', (v) => sound['drives'] = v, w: 62),
                  _seg('Sensitivity', const ['20', '40', '60', '80', '100'], '${sound['sens'] ?? 60}',
                      (v) => sound['sens'] = int.parse(v), w: 44),
                ]),
              ),
            ]),
          ),
          const SizedBox(height: 12),
          Row(children: [
            const Expanded(
              child: Text('The sound comes from the box'"'"'s mic: OPTIONS > AUDIO.',
                  style: TextStyle(color: Color(0x99FFFFFF), fontSize: 11)),
            ),
            const SizedBox(width: 8),
            if (group > 0) ...[
              DialogButton('Tap more', width: 110, onTap: () {
                _save();
                widget.onTapMore(group);
              }),
              const SizedBox(width: 8),
            ],
            DialogButton('Ok', onTap: _save),
            const SizedBox(width: 8),
            DialogButton('Cancel', onTap: () => Navigator.pop(context)),
          ]),
        ]),
      ),
    );
  }
}
