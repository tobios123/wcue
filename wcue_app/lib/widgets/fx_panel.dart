// fx_panel.dart -- one FX generator for the selection (WCUE_REQUIREMENTS.md
// 4.13, R23): the FX buttons of its kind (intensity / colour / position /
// beam), NONE, and Size / Speed / Phase, as Classic's FX dialog. The FX lives
// in the programmer (`fx` command); RECORD puts it in the cue.

import 'dart:async';

import 'package:wcue_ui/app_button.dart';
import 'package:wcue_ui/app_theme.dart';
import 'package:wcue_ui/edit_controls.dart';
import 'package:flutter/material.dart';

import '../proto/box_client.dart';

class FxDef {
  final String id, label;
  final bool isNew; // new in WCUE LED (Classic didn't have it): shown blue
  const FxDef(this.id, this.label, [this.isNew = false]);
}

const kIntensityFxDefs = [
  FxDef('sine', 'SINE'), FxDef('ramp', 'RAMP'), FxDef('invramp', 'INV RAMP'), FxDef('square', 'SQUARE'),
  FxDef('random', 'RANDOM'), FxDef('pulse', 'PULSE', true), FxDef('flicker', 'FLICKER', true),
  FxDef('chase', 'CHASE', true),
];
const kColourFxDefs = [
  FxDef('rainbow', 'RAINBOW'), FxDef('random', 'RANDOM'), FxDef('sines', 'FULL SINES'),
  FxDef('twinkle', 'FULL TWINKLE'), FxDef('steps', 'STEPS', true), FxDef('fade', 'FADE', true),
  FxDef('paletterun', 'PALETTE RUN', true), FxDef('flicker', 'FLICKER', true), FxDef('whiteflick', 'WHITE FLICK', true),
  FxDef('pulse', 'PULSE', true), FxDef('snap', 'SNAP', true),
];
const kPositionFxDefs = [
  FxDef('circle', 'CIRCLE'), FxDef('eight', 'EIGHT'), FxDef('square', 'SQUARE'), FxDef('pan', 'PAN'),
  FxDef('tilt', 'TILT'), FxDef('random', 'RANDOM'), FxDef('eightv', 'EIGHT V', true), FxDef('diamond', 'DIAMOND', true),
  FxDef('cross', 'CROSS', true), FxDef('zigzag', 'ZIGZAG', true), FxDef('steps2', 'STEPS 2', true),
  FxDef('steps3', 'STEPS 3', true), FxDef('steps4', 'STEPS 4', true), FxDef('lift', 'LIFT', true),
  FxDef('burst', 'BURST', true), FxDef('ballyhoo', 'BALLYHOO', true),
];
const kBeamFxDefs = [
  FxDef('steps2', 'STEPS 2', true), FxDef('steps3', 'STEPS 3', true), FxDef('steps4', 'STEPS 4', true),
  FxDef('ramp', 'RAMP', true), FxDef('zoomchase', 'ZOOM CHASE', true), FxDef('focuschase', 'FOCUS CHASE', true),
  FxDef('irischase', 'IRIS CHASE', true),
];

/// The programmer's FX of [kind], or {} when none runs.
Map<String, dynamic> currentFx(BoxClient c, String kind) {
  for (final f in c.state.list('programmer/fx')) {
    if (f is Map && f['kind'] == kind) return f.cast<String, dynamic>();
  }
  return const {};
}

class FxPanel extends StatefulWidget {
  final BoxClient client;
  final String kind;
  final List<FxDef> fxs;
  final String title;

  /// Extra fields sent with the FX (colours from, the beam attribute ...).
  final Map<String, dynamic> extra;

  /// The kind's own options, under the buttons (they call [FxPanelState.update]).
  final Widget Function(Map<String, dynamic> cur, void Function(Map<String, dynamic>) update)? options;
  final bool enabled;
  const FxPanel(
      {super.key,
      required this.client,
      required this.kind,
      required this.fxs,
      required this.title,
      this.extra = const {},
      this.options,
      this.enabled = true});

  @override
  State<FxPanel> createState() => FxPanelState();
}

class FxPanelState extends State<FxPanel> {
  /// The FX's faders: Size, Speed, Phase, and per kind Fade / Depth (colour),
  /// Fade (beam: steps of zoom, iris ... fade; wheel slots snap), Width /
  /// Height (position).
  List<(String, String, int)> get _faders => [
        ('Size', 'size', 49152),
        ('Speed', 'speed', 32768),
        ('Phase', 'phase', 0),
        if (widget.kind == 'colour') ...[
          if ('${currentFx(c, 'colour')['fx'] ?? ''}'.startsWith('steps')) ('Fade', 'fade', 0),
          ('Depth', 'depth', 65535),
        ],
        if (widget.kind == 'beam') ('Fade', 'fade', 0),
        if (widget.kind == 'position') ...[('Width', 'width', 65535), ('Height', 'height', 65535)],
      ];

  Map<String, dynamic> _pending = {};
  Timer? _t;

  BoxClient get c => widget.client;

  @override
  void dispose() {
    _t?.cancel();
    if (_pending.isNotEmpty) c.send(_pending);
    super.dispose();
  }

  /// Sends the FX with [changes] over what runs now (faders coalesced).
  void update(Map<String, dynamic> changes, {bool now = false}) {
    final cur = currentFx(c, widget.kind);
    final fx = changes['fx'] ?? cur['fx'];
    if (fx == null) return;
    _pending = {
      't': 'fx',
      'kind': widget.kind,
      'size': cur['size'] ?? 49152,
      'speed': cur['speed'] ?? 32768,
      'phase': cur['phase'] ?? 0,
      for (final k in const ['from', 'pal', 'attr', 'smooth', 'slots', 'dir', 'fade', 'depth', 'width', 'height', 'count'])
        if (cur[k] != null) k: cur[k],
      ...widget.extra,
      ...changes,
      'fx': fx,
    };
    if (now) {
      _flush();
    } else {
      _t ??= Timer(const Duration(milliseconds: 60), _flush);
    }
  }

  void _flush() {
    _t = null;
    if (_pending.isEmpty) return;
    c.send(_pending);
    _pending = {};
  }

  @override
  Widget build(BuildContext context) {
    final cur = currentFx(c, widget.kind);
    final on = '${cur['fx'] ?? ''}';
    double lvl(String k, int d) => (((cur[k] as num?) ?? d) / 257).toDouble();
    final en = widget.enabled;
    return AppPanel(
      padding: const EdgeInsets.all(6),
      child: Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Row(children: [
              Text(widget.title, style: appHeader),
              const SizedBox(width: 8),
              const Spacer(),
              AppButtonGroup(children: [
                AppButton('NONE',
                    width: 64,
                    height: 28,
                    onTap: en && on.isNotEmpty ? () => c.send({'t': 'fx', 'kind': widget.kind, 'fx': 'none'}) : null),
              ]),
            ]),
            const SizedBox(height: 4),
            Expanded(
              child: SingleChildScrollView(
                child: Wrap(spacing: 3, runSpacing: 3, children: [
                  for (final f in widget.fxs)
                    AppButton(f.label,
                        width: 104,
                        height: 30,
                        lit: on == f.id,

                        onTap: !en
                            ? null
                            : on == f.id
                                ? () => c.send({'t': 'fx', 'kind': widget.kind, 'fx': 'none'})
                                : () => update({'fx': f.id}, now: true)),
                ]),
              ),
            ),
            if (widget.options != null) ...[
              const SizedBox(height: 4),
              widget.options!(cur, (ch) => update(ch, now: true)),
            ],
            if (widget.kind != 'position') ...[
              // the order the heads take the phase in: forwards, backwards, out from the middle
              const SizedBox(height: 4),
              fxOption('Direction', const [('fwd', '→'), ('back', '←'), ('out', '↔')], '${cur['dir'] ?? 'fwd'}',
                  (v) => update({'dir': v}, now: true)),
            ],
          ]),
        ),
        const SizedBox(width: 6),
        SizedBox(
          width: 57.0 * _faders.length,
          child: Row(children: [
            for (final (label, key, def) in _faders)
              Expanded(
                child: LedFader(
                  label: label,
                  value: lvl(key, def),
                  colour: const Color(0xFFFFD740),
                  onChanged: en && on.isNotEmpty ? (v) => update({key: (v * 257).round()}) : null,
                ),
              ),
          ]),
        ),
      ]),
    );
  }
}

/// A small row of choice buttons for FX options ("Colours from", "Smooth" ...).
Widget fxOption(String label, List<(String, String)> choices, String current, ValueChanged<String> onPick) =>
    Row(mainAxisSize: MainAxisSize.min, children: [
      Text(label, style: const TextStyle(color: AppColors.header, fontSize: 12)),
      const SizedBox(width: 6),
      AppButtonGroup(children: [
        for (final (id, l) in choices)
          AppButton(l, width: l.length <= 2 ? 34 : 74, height: 26, lit: current == id, onTap: () => onPick(id)),
      ]),
    ]);

/// COLOUR FX that bring their own colours (the palette is off while they run).
const kOwnColourFx = {'rainbow', 'random', 'sines'};

/// COLOUR FX that move through the chosen colours (palette or C1-C3).
const kChosenColourFx = {'steps', 'fade', 'snap', 'paletterun'};
