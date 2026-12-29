// The one button of the app (not in dialogs, which keep DialogButton): the
// PLAYBACK top bar's look, like the reference app - dark gradient face, light grey
// bold label. Lit (a mode waiting, an active tab or option): a lighter face
// and a white label. Pressed: lighter too. Disabled (no onTap): a dim label.
// One size everywhere: [appButtonWidth] x [appButtonHeight], unless the place
// sets another (the OPTIONS side columns are taller).

import 'package:flutter/material.dart';

import 'wcue_logo.dart';

const double appButtonHeight = 34;
const double appButtonWidth = 80;

class AppButton extends StatefulWidget {
  final String label;
  final IconData? icon;
  final VoidCallback? onTap;
  final VoidCallback? onLongPress;
  final bool lit;
  final double? width;
  final double height;

  /// An outline colour instead of the normal one (EDIT: red FX buttons when
  /// the loaded cue has that FX, like the reference app).
  final Color? outline;
  const AppButton(this.label,
      {super.key,
      this.icon,
      this.onTap,
      this.onLongPress,
      this.lit = false,
      this.width = appButtonWidth,
      this.height = appButtonHeight,
      this.outline});

  @override
  State<AppButton> createState() => _AppButtonState();
}

class _AppButtonState extends State<AppButton> {
  bool _pressed = false;

  void _press(bool down) {
    if (_pressed != down) setState(() => _pressed = down);
  }

  @override
  Widget build(BuildContext context) {
    final enabled = widget.onTap != null || widget.onLongPress != null;
    final lit = enabled && widget.lit;
    final colour = !enabled
        ? const Color(0xFF454547) // clearly off
        : lit
            ? Colors.white
            : const Color(0xFFB4B4B4);
    return GestureDetector(
      onTap: widget.onTap,
      onLongPress: widget.onLongPress,
      onTapDown: enabled ? (_) => _press(true) : null,
      onTapUp: enabled ? (_) => _press(false) : null,
      onTapCancel: enabled ? () => _press(false) : null,
      child: Container(
        width: widget.width,
        height: widget.height,
        padding: const EdgeInsets.symmetric(horizontal: 4),
        decoration: BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: lit
                ? const [Color(0xFF52575F), Color(0xFF34383F)]
                : _pressed
                    ? const [Color(0xFF444444), Color(0xFF2E2E2E)]
                    : const [Color(0xFF2C2C2C), Color(0xFF1C1C1C)],
          ),
          borderRadius: BorderRadius.circular(4),
          border: Border.all(
              color: widget.outline ?? (lit ? const Color(0xFF7A8696) : const Color(0xFF3A3A3A)),
              width: widget.outline != null ? 1.5 : 1),
        ),
        alignment: Alignment.center,
        child: FittedBox(
          fit: BoxFit.scaleDown,
          child: Row(mainAxisSize: MainAxisSize.min, children: [
            if (widget.icon != null) Icon(widget.icon, color: colour, size: 18),
            if (widget.icon != null && widget.label.isNotEmpty) const SizedBox(width: 4),
            if (widget.label.isNotEmpty)
              Text(widget.label,
                  textAlign: TextAlign.center,
                  style: TextStyle(color: colour, fontSize: 12, fontWeight: FontWeight.bold, height: 1.1)),
          ]),
        ),
      ),
    );
  }
}

/// Buttons joined in one black-rimmed block with thin gaps, like the reference app.
class AppButtonGroup extends StatelessWidget {
  final Axis axis;
  final List<Widget> children;
  const AppButtonGroup({super.key, this.axis = Axis.horizontal, required this.children});

  @override
  Widget build(BuildContext context) => Container(
        padding: const EdgeInsets.all(2),
        decoration: BoxDecoration(color: Colors.black, borderRadius: BorderRadius.circular(6)),
        child: Flex(
          direction: axis,
          mainAxisSize: MainAxisSize.min,
          children: [
            for (var i = 0; i < children.length; i++) ...[
              if (i > 0) const SizedBox(width: 1, height: 1),
              children[i],
            ],
          ],
        ),
      );
}

/// The top bar of every page: [left] buttons, the connection dot (green = on
/// a box, blue = on THIS DEVICE, orange = a node offline, red = not
/// connected; it pulses while the app looks for its box, and a tap opens the
/// connection page), the logo, and [right] buttons. Always the same size; a
/// window too narrow for it shrinks the whole bar evenly.
/// Box IDENTIFY: true while the box blinks (live/identify); the dot goes blue.
final ValueNotifier<bool> topBarIdentify = ValueNotifier(false);

/// A WCUE LED Node that drives a screen is offline: the dot goes orange (no pop-ups).
final ValueNotifier<bool> topBarNodeOffline = ValueNotifier(false);

/// What the app works on, for the dot: a box, THIS DEVICE (the box built
/// into the app: blue), or looking for one (the dot pulses).
enum TopBarLink { box, device, connecting }

final ValueNotifier<TopBarLink> topBarLink = ValueNotifier(TopBarLink.box);

/// A tap on the dot (every page): the app opens its connection page. Null:
/// the dot is only a light.
VoidCallback? topBarDotTap;

/// A tap on the logo (every page): the web app turns full screen on or off.
/// Null: the logo is only a picture.
VoidCallback? topBarLogoTap;

class AppTopBar extends StatelessWidget {
  final List<Widget> left;
  final List<Widget> right;
  final bool connected;

  /// A tap on the dot here, instead of [topBarDotTap] (OPTIONS: its own tab).
  final VoidCallback? onDot;

  /// In the logo's place (a new version of the app); nothing else moves.
  final Widget? notice;
  const AppTopBar({super.key, required this.left, this.right = const [], required this.connected, this.onDot, this.notice});

  static const double height = 56;

  @override
  Widget build(BuildContext context) {
    final link = topBarLink.value;
    final led = topBarIdentify.value
        ? const Color(0xFF29B6F6)
        : !connected
            ? const Color(0xFFFF3B3B)
            : link == TopBarLink.device
                ? const Color(0xFF448AFF)
                : topBarNodeOffline.value
                    ? const Color(0xFFFF9800)
                    : const Color(0xFF44FF44);
    return SizedBox(
      height: height,
      child: LayoutBuilder(
        builder: (context, box) => FittedBox(
          fit: BoxFit.scaleDown,
          alignment: Alignment.centerLeft,
          child: SizedBox(
            width: box.maxWidth < 760 ? 760 : box.maxWidth,
            height: height,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 6),
              child: Row(children: [
                if (left.isNotEmpty) AppButtonGroup(children: left),
                _LinkDot(
                  colour: led,
                  pulse: !connected || link == TopBarLink.connecting,
                  onTap: onDot ?? topBarDotTap,
                ),
                // WCUE LED's logo, like the light page
                if (notice != null)
                  notice!
                else if (topBarLogoTap case final tap?)
                  MouseRegion(
                    cursor: SystemMouseCursors.click,
                    child: GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onTap: tap,
                      // a target larger than the logo, so a finger finds it
                      child: const Padding(padding: EdgeInsets.fromLTRB(0, 14, 14, 14), child: WcueLogo()),
                    ),
                  )
                else
                  const WcueLogo(),
                const Spacer(),
                if (right.isNotEmpty) AppButtonGroup(children: right),
              ]),
            ),
          ),
        ),
      ),
    );
  }
}

// The connection dot: its colour, a slow pulse while the app looks for its
// box, and a flash when a tap is taken (a tap opens the connection page).
class _LinkDot extends StatefulWidget {
  final Color colour;
  final bool pulse;
  final VoidCallback? onTap;
  const _LinkDot({required this.colour, required this.pulse, this.onTap});

  @override
  State<_LinkDot> createState() => _LinkDotState();
}

class _LinkDotState extends State<_LinkDot> with TickerProviderStateMixin {
  late final AnimationController _pulse =
      AnimationController(vsync: this, duration: const Duration(milliseconds: 1100));
  late final AnimationController _flash =
      AnimationController(vsync: this, duration: const Duration(milliseconds: 350), value: 1); // 1: no flash

  @override
  void initState() {
    super.initState();
    _run();
  }

  @override
  void didUpdateWidget(_LinkDot old) {
    super.didUpdateWidget(old);
    if (old.pulse != widget.pulse) _run();
  }

  void _run() {
    if (widget.pulse) {
      _pulse.repeat(reverse: true);
    } else {
      _pulse
        ..stop()
        ..value = 1;
    }
  }

  @override
  void dispose() {
    _pulse.dispose();
    _flash.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final dot = AnimatedBuilder(
      animation: Listenable.merge([_pulse, _flash]),
      builder: (context, _) {
        final p = widget.pulse ? 0.35 + 0.65 * Curves.easeInOut.transform(_pulse.value) : 1.0;
        final f = 1 - _flash.value; // 1 just after a tap, 0 after
        final size = 8 + 6 * f;
        return SizedBox(
          width: 14,
          height: 14,
          child: Center(
            child: Container(
              width: size,
              height: size,
              decoration: BoxDecoration(
                color: widget.colour.withValues(alpha: p),
                shape: BoxShape.circle,
                boxShadow: [
                  BoxShadow(color: widget.colour.withValues(alpha: 0.67 * p), blurRadius: 6 + 10 * p * (0.5 + f)),
                ],
              ),
            ),
          ),
        );
      },
    );
    final tap = widget.onTap;
    // a target larger than the dot, so a finger finds it
    final area = Padding(padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 15), child: dot);
    if (tap == null) return area;
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: () {
          _flash.forward(from: 0);
          tap();
        },
        child: area,
      ),
    );
  }
}
