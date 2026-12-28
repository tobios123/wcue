// COLOUR (DLED2_UX_FLOW.md 2.5, mockups 4.2 and 4.5), two tabs in the top
// bar:
//  - PALETTES & COLOUR FX: the wheel with C1 / C2 / C3 and every emitter
//    fader of the selection; the colour wheel slots with AUTO MATCH (R22f);
//    the palettes (ALL / SOUND / OWN, NEW / EDIT, spread PER GROUP / OVER ALL
//    / SOLID) with the result per group (R22e, R22g); colour FX (4.13).
//  - EFFECTS: WLED's effects with WLED's labels and filters (R67b); the ones
//    the box runs today can be picked, the rest show what comes.
// One pick goes to the box as one command for the whole selection; the box
// mixes it per fixture.

import 'package:dled_ui/app_button.dart';
import 'package:dled_ui/app_theme.dart';
import 'package:dled_ui/dialogs.dart';
import 'package:dled_ui/edit_controls.dart';
import 'package:flutter/material.dart';

import '../data/effects.dart';
import '../gdtf/gdtf.dart';
import '../proto/box_client.dart';
import '../proto/show_view.dart';
import '../widgets/fx_panel.dart';
import '../widgets/palette_view.dart';
import 'edit_screen.dart';

class ColourScreen extends StatefulWidget {
  final BoxClient client;
  final bool effects; // open on the EFFECTS tab
  const ColourScreen({super.key, required this.client, this.effects = false});

  @override
  State<ColourScreen> createState() => _ColourScreenState();
}

class _ColourScreenState extends State<ColourScreen> {
  late bool _effects = widget.effects;
  String _slot = 'C1';
  String _filter = 'all'; // palettes: all / sound / own
  String _spread = 'group';
  String _fxFilter = 'all'; // effects: all / 0 / 1 / 2 / sound / pal
  String _search = '';
  late final ProgSender _prog = ProgSender(widget.client);
  String? _watched;  // the universes RESULT watches

  BoxClient get c => widget.client;

  @override
  void initState() {
    super.initState();
    c.editing(true);
  }

  @override
  void dispose() {
    _prog.dispose();
    c.subscribe();  // no more DMX for RESULT
    c.editing(false);
    super.dispose();
  }

  List<double> get _rgb {
    final col = c.state.obj('programmer/colours/$_slot');
    final rgb = (col['rgb'] as List?) ??
        (_slot == 'C1' && col['empty'] != true ? const [65535, 43690, 0] : const [0, 0, 0]); // WLED's defaults
    return [for (final v in rgb) ((v as num) / 257).toDouble()];
  }

  int get _palette => (c.state.get('programmer/palette/id') as num?)?.toInt() ?? -1;
  // the spread of the palette that runs (a loaded cue's own), else the last one picked here
  String get _spreadNow => _palette >= 0 ? '${c.state.get('programmer/palette/spread') ?? 'group'}' : _spread;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: c,
        builder: (context, _) {
          final sel = c.state.selection;
          final groups = [for (final g in c.state.list('programmer/selection/groups')) (g as num).toInt()];
          // the groups, plus the fixtures selected outside them ("ALL PARS + 1 fixture")
          final inGroups = {for (final g in groups) ...c.state.list('groups/$g/fixtures').map((f) => (f as num).toInt())};
          final extra = sel.where((f) => !inGroups.contains(f)).length;
          final what = [
            for (final g in groups) '${c.state.get('groups/$g/name') ?? 'Group $g'}',
            if (extra > 0 || groups.isEmpty) '$extra fixture${extra == 1 ? '' : 's'}',
          ].join(' + ');
          return Scaffold(
            backgroundColor: AppColors.background,
            body: SafeArea(
              child: Column(children: [
                AppTopBar(
                  connected: c.connected,
                  left: [
                    AppButton('PALETTES & COLOUR FX',
                        width: 170, lit: !_effects, onTap: () => setState(() => _effects = false)),
                    AppButton('EFFECTS', lit: _effects, onTap: () => setState(() => _effects = true)),
                  ],
                  right: [AppButton('‹', onTap: () => Navigator.of(context).pop())],
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(12, 0, 8, 6),
                  child: Row(children: [
                    Text(_effects ? 'COLOUR - EFFECTS' : 'COLOUR', style: appHeader),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text(sel.isEmpty ? 'nothing selected' : '$what selected',
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(color: Color(0x61FFFFFF), fontSize: 10)),
                    ),
                  ]),
                ),
                Expanded(child: _effects ? _effectsTab(sel) : _coloursTab(sel)),
              ]),
            ),
          );
        },
      );

  // --- PALETTES & COLOUR FX -------------------------------------------------------

  Widget _coloursTab(List<int> sel) {
    final colourAttrs = c.state.attrsOf(sel).where((a) => a.startsWith('Color') && a != 'Color1').toList();
    // the faders show the first selected fixture that has a colour set (a LOADed cue's blue
    // may sit on the third), else the first selected one
    bool hasColour(Map v) => v.keys.any((k) => '$k'.startsWith('Color'));
    final withColour = sel.map((s) => c.state.obj('programmer/values/$s')).where(hasColour).firstOrNull;
    final first = withColour ?? (sel.isEmpty ? null : c.state.obj('programmer/values/${sel.first}'));
    var rgb = _rgb;
    if (_slot == 'C1' && c.state.get('programmer/colours/C1') == null && withColour != null) {
      // no C1 picked here yet: the wheel shows the colour that fixture has (a LOADed cue)
      double ch(String a) => (((withColour[a] as num?) ?? 0) / 257).toDouble();
      rgb = [ch('ColorAdd_R'), ch('ColorAdd_G'), ch('ColorAdd_B')];
    }
    // the colour wheel of the first selected fixture that has one
    BoxFixture? wheelFix;
    for (final s in sel) {
      final f = c.state.fixture(s);
      if (f != null && ((f.modeInfo['sets'] as Map?)?['Color1'] as List?)?.isNotEmpty == true) {
        wheelFix = f;
        break;
      }
    }
    return ListView(padding: const EdgeInsets.fromLTRB(8, 0, 8, 8), children: [
      AppPanel(
        child: SizedBox(
          height: 230,
          child: Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Column(children: [
              AppButtonGroup(axis: Axis.vertical, children: [
                for (var i = 0; i < 3; i++)
                  AppButton('C${i + 1}',
                      width: 46, height: 40, lit: 'C${i + 1}' == _slot, onTap: () => setState(() => _slot = 'C${i + 1}')),
              ]),
              const SizedBox(height: 8),
              // the lit slot holds no colour (black; FX from C1 C2 C3 skip it)
              AppButton('EMPTY', width: 46, height: 32, onTap: () => c.send({'t': 'colour', 'slot': _slot, 'empty': true})),
            ]),
            const SizedBox(width: 4),
            Column(children: [
              for (var i = 0; i < 3; i++)
                Container(
                  width: 14,
                  height: 14,
                  margin: const EdgeInsets.symmetric(vertical: 13),
                  decoration: BoxDecoration(
                      color: slotEmpty(c.state, i) ? Colors.transparent : slotColour(c.state, i),
                      border: Border.all(color: slotEmpty(c.state, i) ? Colors.white24 : Colors.white38),
                      shape: BoxShape.circle),
                ),
            ]),
            const SizedBox(width: 8),
            AspectRatio(
              aspectRatio: 1,
              child: ColourWheel(
                r: rgb[0],
                g: rgb[1],
                b: rgb[2],
                onChanged: (r, g, b) => c.send({
                          't': 'colour',
                          'rgb': [(r * 257).round(), (g * 257).round(), (b * 257).round()],
                          'slot': _slot,
                        }),
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: colourAttrs.isEmpty
                  ? const Center(
                      child: Text('No colour channels in the selection',
                          style: TextStyle(color: AppColors.header, fontSize: 12)))
                  : Row(children: [
                      for (final a in colourAttrs)
                        Expanded(
                          child: LedFader(
                            label: attrLabel(a),
                            value: (((first?[a] as num?) ?? 0) / 257).toDouble(),
                            colour: attrColour(a),
                            onChanged: (v) => _prog.set(sel, a, (v * 257).round()),
                          ),
                        ),
                    ]),
            ),
          ]),
        ),
      ),
      const SizedBox(height: 6),
      _wheelRow(wheelFix, sel),
      const SizedBox(height: 6),
      // the 10 basic colours (as EDIT): they set the lit slot C1 / C2 / C3
      SizedBox(
        height: 30,
        child: Row(children: [
          for (final q in const [
            Color(0xFFFF0000), Color(0xFFFF8000), Color(0xFFFFFF00), Color(0xFF00FF00), Color(0xFF00FFFF),
            Color(0xFF0000FF), Color(0xFF8000FF), Color(0xFFFF00FF), Color(0xFFFFFFFF), Color(0xFFFFD8A0),
          ])
            Expanded(
              child: GestureDetector(
                onTap: sel.isEmpty
                    ? null
                    : () => c.send({
                          't': 'colour',
                          'rgb': [(q.r * 65535).round(), (q.g * 65535).round(), (q.b * 65535).round()],
                          'slot': _slot,
                        }),
                child: Container(
                  margin: const EdgeInsets.symmetric(horizontal: 1.5),
                  decoration: BoxDecoration(
                      color: q, borderRadius: BorderRadius.circular(4), border: Border.all(color: const Color(0xFF5A5E66))),
                ),
              ),
            ),
        ]),
      ),
      const SizedBox(height: 8),
      Builder(builder: (_) {
        _watchDmx(sel);
        return _liveResult(sel);
      }),
      const SizedBox(height: 8),
      _palettes(sel),
      const SizedBox(height: 8),
      SizedBox(
        height: 250,
        child: FxPanel(
          client: c,
          kind: 'colour',
          title: 'COLOUR FX',
          fxs: kColourFxDefs,
          enabled: sel.isNotEmpty,
          extra: {'pal': _palette < 0 ? 0 : _palette},
          options: (cur, update) {
            final fx = '${cur['fx'] ?? ''}';
            if (kOwnColourFx.contains(fx)) {
              return Text('${fx.toUpperCase()} uses its own colours: the palette is off while it runs.',
                  style: const TextStyle(color: AppColors.header, fontSize: 11));
            }
            final from = '${cur['from'] ?? 'palette'}';
            final count = ((cur['count'] as num?) ?? 3).toInt();
            return Wrap(spacing: 12, runSpacing: 4, children: [
              if (kChosenColourFx.contains(fx) || fx.isEmpty)
                fxOption('Colours from', const [('palette', 'PALETTE'), ('slots', 'C1 C2 C3')], from,
                    (v) => update({'from': v, if (v == 'slots' && count > 3) 'count': 3})),
              if (fx == 'steps' || fx == 'fade' || fx == 'snap')
                fxOption('Colours', [for (final n in [2, 3, 4, 5, 6, 8]) if (from != 'slots' || n <= 3) ('$n', '$n')],
                    '$count', (v) => update({'count': int.parse(v)})),
              if (!kChosenColourFx.contains(fx) && fx.isNotEmpty)
                Text('${fx.toUpperCase()} works on the colour underneath (the palette or C1).',
                    style: const TextStyle(color: AppColors.header, fontSize: 11)),
            ]);
          },
        ),
      ),
    ]);
  }

  /// COLOUR WHEEL (mockup 4.2): the wheel of the first selected fixture that has
  /// one, a round swatch per slot (tap: every selected wheel to the slot of that
  /// name), the slot it is on now ringed (read back from the DMX), AUTO MATCH
  /// (C1 and the palettes pick the nearest slot) and how close that slot is.
  Widget _wheelRow(BoxFixture? f, List<int> sel) {
    if (f == null) {
      return const AppPanel(
        padding: EdgeInsets.all(6),
        child: Text('COLOUR WHEEL: no fixture with a colour wheel in the selection',
            style: TextStyle(color: Color(0x80FFFFFF), fontSize: 11)),
      );
    }
    final sets = ((f.modeInfo['sets'] as Map)['Color1'] as List).cast<Map>();
    final match = c.state.get('programmer/wheelMatch') == true;
    Color rgbOf(Map s) => s['rgb'] == null ? Colors.transparent : Color(0xFF000000 | int.parse('${s['rgb']}', radix: 16));
    Map? nearest(num v) {
      Map? best;
      for (final o in sets) {
        if (best == null || ((o['v'] as num) - v).abs() < ((best['v'] as num) - v).abs()) best = o;
      }
      return best;
    }

    // the slot it is on now: from the DMX that goes out, else the programmer
    final i = ((f.modeInfo['attrs'] as List?) ?? const []).indexOf('Color1');
    final dmx = c.dmx[f.universe];
    final at = f.address - 1 + i;
    final out = i >= 0 && dmx != null && at >= 0 && at < 512 ? dmx[at] * 257 : null;
    final prog = c.state.get('programmer/values/${f.boxSlot}/Color1') as num?;
    final now = (out ?? prog) == null ? null : nearest(out ?? prog!);
    // how close that slot is to the picked colour (C1)
    String picked = '';
    if (match && now != null && now['rgb'] != null) {
      final want = _rgb;
      final have = rgbOf(now);
      final d = ((want[0] - have.r * 255).abs() + (want[1] - have.g * 255).abs() + (want[2] - have.b * 255).abs()) / 3;
      picked = 'picked colour = ${'${now['name']}'.toUpperCase()} (${d < 8 ? 'exact' : d < 60 ? 'close' : 'far'})';
    }
    return AppPanel(
      padding: const EdgeInsets.all(6),
      child: Row(children: [
        SizedBox(
          width: 110,
          child: Text('COLOUR WHEEL of ${f.label.isNotEmpty ? f.label : f.model}',
              maxLines: 2, overflow: TextOverflow.ellipsis, style: const TextStyle(color: AppColors.header, fontSize: 11)),
        ),
        Expanded(
          child: SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(children: [
              for (final s in sets)
                GestureDetector(
                  onTap: () {
                    // each selected fixture takes its own slot of that name
                    for (final x in sel) {
                      final fx = c.state.fixture(x);
                      final list = ((fx?.modeInfo['sets'] as Map?)?['Color1'] as List?)?.cast<Map>() ?? const [];
                      for (final o in list) {
                        if (o['name'] == s['name']) _prog.set([x], 'Color1', (o['v'] as num).toInt());
                      }
                    }
                  },
                  child: SizedBox(
                    width: 50,
                    child: Column(mainAxisSize: MainAxisSize.min, children: [
                      Container(
                        width: 24,
                        height: 24,
                        decoration: BoxDecoration(
                          color: rgbOf(s),
                          shape: BoxShape.circle,
                          border: identical(s, now)
                              ? Border.all(color: const Color(0xFFFDD835), width: 3)
                              : Border.all(color: Colors.white38),
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text('${s['name']}'.toUpperCase(),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(color: identical(s, now) ? Colors.white : AppColors.header, fontSize: 9)),
                    ]),
                  ),
                ),
            ]),
          ),
        ),
        Column(crossAxisAlignment: CrossAxisAlignment.end, mainAxisSize: MainAxisSize.min, children: [
          AppButtonGroup(children: [
            AppButton('AUTO MATCH', width: 110, height: 28, lit: match, onTap: () => c.send({'t': 'wheel', 'match': !match})),
          ]),
          const SizedBox(height: 3),
          Text(picked.isNotEmpty ? picked : 'now: ${now?['name'] ?? '-'}',
              style: const TextStyle(color: AppColors.header, fontSize: 10)),
        ]),
      ]),
    );
  }

  Widget _palettes(List<int> sel) {
    final own = ownPaletteIds(c.state);
    final ids = switch (_filter) {
      'own' => own,
      'sound' => kSoundPalettes.keys.toList(),
      _ => paletteIds(c.state),
    };
    final active = _palette;
    // the lit palette again: off; another: on (it also stops a colour FX that has its own colours)
    void pick(int id) => c.send({'t': 'palette', 'id': id == active ? -1 : id, 'spread': _spreadNow});
    final ownFx = '${currentFx(c, 'colour')['fx'] ?? ''}';
    // an effect that takes colour 1 only (Solid ...): WLED hides the palettes there
    final effNow = kEffects.where((e) => e.id.isNotEmpty && e.id == c.state.obj('programmer/effect')['fx']).firstOrNull;
    final noPalEffect = effNow != null && !effNow.palette;
    final greyed = kOwnColourFx.contains(ownFx) || noPalEffect;
    return AppPanel(
      padding: const EdgeInsets.all(6),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Wrap(spacing: 8, runSpacing: 4, crossAxisAlignment: WrapCrossAlignment.center, children: [
          const Text('PALETTES', style: appHeader),
          AppButtonGroup(children: [
            AppButton('ALL ${paletteIds(c.state).length}',
                width: 70, height: 28, lit: _filter == 'all', onTap: () => setState(() => _filter = 'all')),
            AppButton('SOUND ${kSoundPalettes.length}', width: 70, height: 28, lit: _filter == 'sound', onTap: () => setState(() => _filter = 'sound')),
            AppButton('OWN ${own.length}',
                width: 66, height: 28, lit: _filter == 'own', onTap: () => setState(() => _filter = 'own')),
          ]),
          AppButtonGroup(children: [
            AppButton('NEW', width: 52, height: 28, onTap: () => _editPalette(null)),
            AppButton('EDIT', width: 52, height: 28, onTap: active >= 200 ? () => _editPalette(active) : null),
          ]),
          const Text('spread', style: TextStyle(color: AppColors.header, fontSize: 12)),
          AppButtonGroup(children: [
            for (final (id, l) in const [('group', 'PER GROUP'), ('all', 'OVER ALL'), ('solid', 'SOLID')])
              AppButton(l, width: 82, height: 28, lit: _spreadNow == id, onTap: () {
                setState(() => _spread = id);
                if (active >= 0 && sel.isNotEmpty) c.send({'t': 'palette', 'id': active, 'spread': id});
              }),
          ]),
        ]),
        if (c.state.obj('programmer/effect')['fx'] case final String eff when eff.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(top: 4),
            child: Text(
                noPalEffect
                    ? 'EFFECT ${effNow.name} uses C1 only, no palette (as WLED): picking a palette stops it and shows the palette.'
                    : 'EFFECT ${kEffects.where((e) => e.id == eff).firstOrNull?.name ?? eff} runs: the palette and C1 C2 C3 colour it (as WLED; no palette = C1).',
                style: const TextStyle(color: AppColors.header, fontSize: 11)),
          ),
        if (kOwnColourFx.contains(ownFx))
          Padding(
            padding: const EdgeInsets.only(top: 4),
            child: Text('${ownFx.toUpperCase()} runs with its own colours: picking a palette stops it.',
                style: const TextStyle(color: AppColors.header, fontSize: 11)),
          ),
        const SizedBox(height: 4),
        SizedBox(
          height: 200,
          child: Opacity(
            opacity: greyed ? 0.4 : 1,
            child: ids.isEmpty
              ? Center(
                  child: Text(
                      _filter == 'sound'
                          ? 'The sound palettes (Ratio, Hue, Spectrum) come with the mic (OPTIONS > AUDIO)'
                          : 'No own palettes yet: NEW makes one',
                      style: const TextStyle(color: AppColors.header, fontSize: 12)))
              : GridView.builder(
                  gridDelegate:
                      const SliverGridDelegateWithMaxCrossAxisExtent(maxCrossAxisExtent: 150, mainAxisExtent: 46),
                  itemCount: ids.length,
                  itemBuilder: (_, i) => PaletteTile(
                    name: paletteName(c.state, ids[i]),
                    stops: paletteStops(c.state, ids[i]),
                    lit: ids[i] == active,
                    own: ids[i] >= 200,
                    sound: kSoundPalettes.containsKey(ids[i]),
                    onTap: sel.isEmpty ? null : () => pick(ids[i]),
                  ),
                ),
          ),
        ),
      ]),
    );
  }

  /// RESULT (closed loop): what each selected fixture really sends now, read
  /// back from the box's DMX (the frames the DMX monitor uses) and turned into
  /// colours: RGB / W / A / UV / CMY per cell, the dimmer, a colour wheel's slot.
  Widget _liveResult(List<int> sel) {
    final rows = <Widget>[];
    for (final s in sel.take(12)) {
      final f = c.state.fixture(s);
      if (f == null || f.matrix != null || !f.isPatched) continue;
      final dmx = c.dmx[f.universe];
      final attrs = [for (final a in (f.modeInfo['attrs'] as List?) ?? const []) '$a'];
      if (dmx == null || attrs.isEmpty) continue;
      // channel -> (attribute, cell), as the box numbers the cells
      final seen = <String, int>{};
      final cells = <int, Map<String, int>>{};
      final shared = <String, int>{};
      for (var i = 0; i < attrs.length; i++) {
        final a = attrs[i];
        if (a.isEmpty || a.endsWith('.fine')) continue;
        final at = f.address - 1 + i;
        if (at < 0 || at >= 512) continue;
        final k = seen[a] = (seen[a] ?? -1) + 1;
        (cells[k] ??= {})[a] = dmx[at];
        if (k == 0) shared[a] = dmx[at];
      }
      final dimmer = shared.containsKey('Dimmer') ? shared['Dimmer']! / 255 : 1.0;
      // intensity 0: the fixture is dark, but the swatch still shows the colour it
      // would have (with a note), else a palette or effect looks like it does nothing
      final dark = dimmer < 0.02;
      final dim = dark ? 1.0 : dimmer;
      final swatches = <Color>[];
      String how = '';
      for (final cell in cells.values) {
        double ch(String a) => (cell[a] ?? 0) / 255;
        var r = ch('ColorAdd_R'), g = ch('ColorAdd_G'), b = ch('ColorAdd_B');
        if (cell.keys.any((a) => a.startsWith('ColorSub'))) {
          r = 1 - ch('ColorSub_C');
          g = 1 - ch('ColorSub_M');
          b = 1 - ch('ColorSub_Y');
        }
        final w = ch('ColorAdd_W'), am = ch('ColorAdd_RY'), uv = ch('ColorAdd_UV');
        if (!cell.keys.any((a) => a.startsWith('ColorAdd') || a.startsWith('ColorSub'))) continue;
        r = (r + w + am + uv * 0.4).clamp(0.0, 1.0);
        g = (g + w + am * 0.75).clamp(0.0, 1.0);
        b = (b + w + uv).clamp(0.0, 1.0);
        swatches.add(Color.fromARGB(255, (r * dim * 255).round(), (g * dim * 255).round(), (b * dim * 255).round()));
      }
      if (swatches.isNotEmpty) {
        final emitters = [
          if (attrs.contains('ColorAdd_R')) 'RGB',
          if (attrs.contains('ColorAdd_W')) 'W',
          if (attrs.contains('ColorAdd_RY')) 'A',
          if (attrs.contains('ColorAdd_UV')) 'UV',
          if (attrs.any((a) => a.startsWith('ColorSub'))) 'CMY',
        ].join(' + ');
        how = swatches.length > 1 ? '$emitters, ${swatches.length} cells' : emitters;
      } else if (shared.containsKey('Color1')) {
        // a colour wheel: the slot whose value is nearest
        final sets = (((f.modeInfo['sets'] as Map?)?['Color1'] as List?) ?? const []).cast<Map>();
        final v = shared['Color1']! * 257;
        Map? best;
        for (final o in sets) {
          if (best == null || ((o['v'] as num) - v).abs() < ((best['v'] as num) - v).abs()) best = o;
        }
        if (best != null) {
          final hex = best['rgb'] == null ? 0xFFFFFF : int.parse('${best['rgb']}', radix: 16);
          final col = Color(0xFF000000 | hex);
          swatches.add(Color.fromARGB(255, (col.r * 255 * dim).round(), (col.g * 255 * dim).round(), (col.b * 255 * dim).round()));
          how = 'wheel: ${best['name']}';
        }
      }
      if (swatches.isEmpty) continue;
      // where the colour comes from: what the programmer holds for it, else a playback
      final pv = c.state.obj('programmer/values/$s');
      bool inList(String path) => ((c.state.get(path) as List?) ?? const []).contains(s);
      final pal = c.state.obj('programmer/palette');
      final from = [
        if (pv.keys.any((k) => k.startsWith('Color')))
          // in the fixture's channel order (R G B W); a wheel by its slot (shown left)
          'set: ${attrs.toSet().where((k) => k.startsWith('Color') && pv.containsKey(k)).map((k) => k == 'Color1' ? 'wheel' : '${attrLabel(k)} ${((pv[k] as num) / 257).round()}').join(' ')}',
        if (((pal['parts'] as List?) ?? const []).any((p) => (p as List).contains(s))) 'palette ${paletteName(c.state, (pal['id'] as num).toInt())}',
        if (inList('programmer/effect/fixtures')) 'effect',
        if ((currentFx(c, 'colour')['fixtures'] as List?)?.contains(s) ?? false) 'colour FX',
      ];
      how = '$how  ·  ${from.isEmpty ? 'nothing set here (a playback)' : from.join(', ')}';
      rows.add(Padding(
        padding: const EdgeInsets.only(top: 3),
        child: Row(children: [
          SizedBox(
              width: 110,
              child: Text(f.label.isNotEmpty ? f.label : '${f.boxSlot} ${f.model}',
                  overflow: TextOverflow.ellipsis, style: const TextStyle(color: AppColors.text, fontSize: 11))),
          for (final col in swatches.take(24))
            Container(
              width: 16,
              height: 16,
              margin: const EdgeInsets.only(right: 2),
              decoration: BoxDecoration(color: col, border: Border.all(color: Colors.white24), borderRadius: BorderRadius.circular(3)),
            ),
          const SizedBox(width: 6),
          Expanded(
            child: Text.rich(
              TextSpan(children: [
                TextSpan(text: how),
                if (dark)
                  const TextSpan(
                      text: '  ·  intensity 0: dark now (raise In in EDIT)', style: TextStyle(color: Color(0xFFFFD740))),
              ]),
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(color: AppColors.header, fontSize: 10),
            ),
          ),
        ]),
      ));
    }
    return AppPanel(
      padding: const EdgeInsets.all(6),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        const Text('RESULT: what the selection sends now (read back from the DMX)', style: TextStyle(color: AppColors.header, fontSize: 11)),
        if (rows.isEmpty)
          const Padding(
            padding: EdgeInsets.only(top: 4),
            child: Text('no colour channels in the selection', style: TextStyle(color: Color(0x80FFFFFF), fontSize: 11)),
          ),
        ...rows,
      ]),
    );
  }

  /// The DMX of the selection's universes comes in while COLOUR is open (RESULT).
  void _watchDmx(List<int> sel) {
    final unis = {
      for (final s in sel)
        if (c.state.fixture(s) case final f? when f.matrix == null) f.universe
    }.where((u) => u >= 1 && u <= 4).toList()
      ..sort();
    final key = unis.join(',');
    if (key == _watched) return;
    _watched = key;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) c.subscribe(dmx: unis);
    });
  }

  Future<void> _editPalette(int? id) async {
    var n = id ?? 201;
    if (id == null) {
      while (c.state.get('palettes/$n') != null) {
        n++;
      }
    }
    final old = c.state.obj('palettes/$n');
    final stops = <List<dynamic>>[
      for (final s in (old['stops'] as List?) ?? const [])
        if (s is List) List.of(s),
    ];
    if (stops.isEmpty) {
      stops.addAll([
        [0, 'ff0000'],
        [128, '0000ff'],
        [255, '000000'],
      ]);
    }
    await showDialog<void>(
      context: context,
      builder: (_) => _PaletteEditor(
        name: '${old['name'] ?? 'Own $n'}',
        stops: stops,
        onOk: (name, s) => c.set('palettes/$n', {'name': name, 'stops': s}),
        onDelete: id == null ? null : () => c.del('palettes/$n'),
      ),
    );
  }

  // --- EFFECTS ----------------------------------------------------------------------

  Widget _effectsTab(List<int> sel) {
    final eff = c.state.obj('programmer/effect');
    final on = '${eff['fx'] ?? ''}';
    final pal = _palette < 0 ? 0 : _palette;
    bool keep(EffectEntry e) {
      if (_search.isNotEmpty && !e.name.toLowerCase().contains(_search.toLowerCase())) return false;
      return switch (_fxFilter) {
        '0' => e.onePixel,
        '1' => e.d1,
        '2' => e.d2,
        'sound' => e.volume || e.frequency,
        'pal' => e.palette,
        _ => true,
      };
    }

    final list = kEffects.where(keep).toList();
    int count(bool Function(EffectEntry) f) => kEffects.where(f).length;
    void send(Map<String, dynamic> ch) => c.send({
          't': 'effect',
          'fx': on.isEmpty ? 'solid' : on,
          'sx': eff['sx'] ?? 128,
          'ix': eff['ix'] ?? 128,
          for (final k in const ['c1', 'c2', 'c3', 'o1', 'o2', 'o3', 'text', 'layout'])
            if (eff[k] != null) k: eff[k],
          'pal': pal,
          ...ch,
        });
    // WLED's controls of the running effect: speed, intensity, custom 1-3, option 1-3
    final entry = on.isEmpty ? null : kEffects.where((e) => e.id == on).firstOrNull;
    final names = (entry?.controls ?? '!,!').split(',');
    String? ctl(int i, String usual) {
      if (i >= names.length || names[i].isEmpty) return null;
      return names[i] == '!' ? usual : names[i];
    }

    final faders = [
      for (final (i, k, usual, def) in const [(0, 'sx', 'Speed', 128), (1, 'ix', 'Intensity', 128), (2, 'c1', 'Custom 1', 128), (3, 'c2', 'Custom 2', 128), (4, 'c3', 'Custom 3', 16)])
        if (ctl(i, usual) case final label?) (label, k, def),
    ];
    final options = [
      for (final (i, k) in const [(5, 'o1'), (6, 'o2'), (7, 'o3')])
        if (ctl(i, 'Option') case final label?) (label, k),
    ];
    return Padding(
      padding: const EdgeInsets.fromLTRB(8, 0, 8, 8),
      child: Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Expanded(
          child: AppPanel(
            padding: const EdgeInsets.all(6),
            child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              Wrap(spacing: 6, runSpacing: 4, crossAxisAlignment: WrapCrossAlignment.center, children: [
                AppButtonGroup(children: [
                  for (final (id, l) in [
                    ('all', 'ALL ${kEffects.length}'),
                    ('0', '1 PIXEL ${count((e) => e.onePixel)}'),
                    ('1', '1D ${count((e) => e.d1)}'),
                    ('2', '2D ${count((e) => e.d2)}'),
                    ('sound', 'SOUND ${count((e) => e.volume || e.frequency)}'),
                    ('pal', 'PALETTE'),
                  ])
                    AppButton(l, width: 76, height: 28, lit: _fxFilter == id, onTap: () => setState(() => _fxFilter = id)),
                ]),
                SizedBox(
                  width: 160,
                  height: 30,
                  child: TextField(
                    style: const TextStyle(color: AppColors.text, fontSize: 13),
                    decoration: const InputDecoration(
                      hintText: 'search',
                      hintStyle: TextStyle(color: Color(0x61FFFFFF)),
                      isDense: true,
                      border: OutlineInputBorder(),
                    ),
                    onChanged: (v) => setState(() => _search = v),
                  ),
                ),
              ]),
              const SizedBox(height: 6),
              Expanded(
                child: GridView.builder(
                  gridDelegate:
                      const SliverGridDelegateWithMaxCrossAxisExtent(maxCrossAxisExtent: 170, mainAxisExtent: 44),
                  itemCount: list.length,
                  itemBuilder: (_, i) => _effectTile(list[i], on, sel.isNotEmpty, send),
                ),
              ),
            ]),
          ),
        ),
        const SizedBox(width: 6),
        SizedBox(
          width: 210,
          child: AppPanel(
            padding: const EdgeInsets.all(6),
            child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              Text(on.isEmpty ? 'no effect' : kEffects.firstWhere((e) => e.id == on, orElse: () => kEffects.first).name,
                  style: appHeader),
              const SizedBox(height: 4),
              // as WLED: the effect draws with the palette and C1-C3 (Default: most effects use C1)
              Text(
                  entry != null && !entry.palette
                      ? 'Palette: not used (this effect takes C1)'
                      : pal == 0
                          ? 'Palette: Default (most effects: C1)'
                          : 'Palette: ${paletteName(c.state, pal)}',
                  style: const TextStyle(color: AppColors.text, fontSize: 12)),
              const SizedBox(height: 2),
              if (pal != 0 && (entry == null || entry.palette))
                SizedBox(height: 14, child: PaletteBar(stops: paletteStops(c.state, pal))),
              const SizedBox(height: 4),
              Row(children: [
                for (var i = 0; i < 3; i++) ...[
                  Text('C${i + 1}', style: const TextStyle(color: AppColors.text, fontSize: 11)),
                  Container(
                    width: 22,
                    height: 14,
                    margin: const EdgeInsets.only(left: 3, right: 8),
                    decoration: BoxDecoration(
                        color: slotColour(c.state, i),
                        border: Border.all(color: Colors.white38),
                        borderRadius: BorderRadius.circular(3)),
                  ),
                ],
              ]),
              const SizedBox(height: 4),
              const Text('palette and C1 C2 C3 colour the effect (as WLED): change them on the PALETTES & COLOUR FX tab',
                  style: TextStyle(color: Color(0x61FFFFFF), fontSize: 10)),
              const SizedBox(height: 6),
              Expanded(
                child: Row(children: [
                  for (final (l, k, def) in faders)
                    Expanded(
                      child: LedFader(
                        label: l.length > 9 ? l.substring(0, 9) : l,
                        value: ((eff[k] as num?) ?? def).toDouble(),
                        colour: const Color(0xFFFFD740),
                        onChanged: on.isEmpty ? null : (v) => send({k: v.round()}),
                      ),
                    ),
                ]),
              ),
              if (on == 'scrolling_text') ...[
                const SizedBox(height: 4),
                AppButton('TEXT: ${(eff['text'] as String?)?.isNotEmpty == true ? eff['text'] : '(date and time)'}',
                    width: 194,
                    height: 28,
                    onTap: () => showDialog<void>(
                          context: context,
                          builder: (_) => NameDialog(
                              title: 'SCROLLING TEXT (#TIME, #DATE, #DDDD ...; empty = date and time)',
                              initial: '${eff['text'] ?? ''}',
                              onOk: (v) => send({'text': v.length > 64 ? v.substring(0, 64) : v})),
                        )),
              ],
              if (options.isNotEmpty) ...[
                const SizedBox(height: 4),
                Wrap(spacing: 3, runSpacing: 3, children: [
                  for (final (l, k) in options)
                    AppButton(l, width: 96, height: 26, lit: eff[k] == true, onTap: () => send({k: eff[k] != true})),
                ]),
              ],
              const SizedBox(height: 6),
              AppButtonGroup(children: [
                AppButton('use LAYOUT positions', width: 194, height: 28, lit: eff['layout'] != false,
                    onTap: on.isEmpty ? null : () => send({'layout': eff['layout'] == false})),
              ]),
              const SizedBox(height: 4),
              Text(_howItRuns(sel, entry, eff['layout'] != false), style: const TextStyle(color: AppColors.text, fontSize: 11)),
              const SizedBox(height: 6),
              AppButtonGroup(children: [
                AppButton('NONE', width: 194, height: 30, onTap: on.isEmpty ? null : () => c.send({'t': 'effect', 'fx': 'none'})),
              ]),
              const SizedBox(height: 6),
              const Text(
                  'On fixtures each head (or cell of a bar) is one pixel, in selection order (2D: over LAYOUT when every head is placed). Labels as WLED: 1 PIXEL also works on one fixture, 2D needs a matrix or LAYOUT, ♪ sound, PAL uses the palette. Greyed: not ported (image, copy). Sound effects follow the mic on the box (OPTIONS > AUDIO); the PC box simulates it.',
                  style: TextStyle(color: Color(0x80FFFFFF), fontSize: 10)),
            ]),
          ),
        ),
      ]),
    );
  }

  /// EFFECTS: how the effect runs on the selection (mockup 4.5).
  String _howItRuns(List<int> sel, EffectEntry? e, bool useLayout) {
    if (sel.isEmpty) return 'Select fixtures or screens';
    final fx = c.state.obj('fixtures');
    var screens = 0, heads = 0, cells = 0, placed = 0;
    for (final s in sel) {
      final f = fx['$s'];
      if (f is! Map) continue;
      final isPlaced = c.state.get('layout/$s') != null;
      if (f['matrix'] != null) {
        screens++;
      } else {
        heads++;
        final mode = ((c.state.obj('library/${f['type']}')['modes'] as List?) ?? const [])
            .whereType<Map>()
            .firstWhere((m) => m['name'] == f['mode'], orElse: () => const {});
        cells += ((mode['cells'] as num?) ?? 1).toInt();
      }
      if (isPlaced) placed++;
    }
    final twoD = e != null && e.d2;
    final parts = <String>[];
    if (heads > 0) {
      parts.add(twoD && useLayout && placed == screens + heads
          ? '$heads fixtures ($cells pixels) over the LAYOUT'
          : '$heads fixtures as a line of $cells pixels, in selection order');
    }
    if (screens > 0) {
      parts.add(twoD && useLayout && placed == screens + heads && heads + screens > 1
          ? '$screens screen${screens == 1 ? '' : 's'} showing their part of the same picture'
          : '$screens screen${screens == 1 ? '' : 's'} running it on their node');
    }
    return parts.join('; ');
  }

  Widget _effectTile(EffectEntry e, String on, bool canPick, void Function(Map<String, dynamic>) send) {
    final runs = e.id.isNotEmpty;
    final lit = runs && e.id == on;
    final tags = [
      if (e.onePixel) '1PX',
      if (e.d1) '1D',
      if (e.d2) '2D',
      if (e.volume) '♪VOL',
      if (e.frequency) '♪FREQ',
      if (e.palette) 'PAL',
    ];
    return GestureDetector(
      onTap: runs && canPick ? () => lit ? c.send({'t': 'effect', 'fx': 'none'}) : send({'fx': e.id}) : null,
      child: Container(
        margin: const EdgeInsets.all(2),
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 3),
        decoration: BoxDecoration(
          color: lit ? const Color(0xFF34404E) : const Color(0xFF1B232D),
          border: Border.all(color: lit ? Colors.white : const Color(0xFF5A5E66), width: lit ? 2 : 1),
          borderRadius: BorderRadius.circular(6),
        ),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisAlignment: MainAxisAlignment.center, children: [
          Text(e.name,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(color: runs ? AppColors.text : const Color(0x55FFFFFF), fontSize: 12)),
          Text(tags.join(' '),
              style: TextStyle(color: runs ? const Color(0xFF29B6F6) : const Color(0x33FFFFFF), fontSize: 9)),
        ]),
      ),
    );
  }
}

/// NEW / EDIT of an own palette (R117): name and stops (position 0-255,
/// colour as hex, and UV, which a palette entry can carry, R45).
class _PaletteEditor extends StatefulWidget {
  final String name;
  final List<List<dynamic>> stops;
  final void Function(String name, List<List<dynamic>> stops) onOk;
  final VoidCallback? onDelete;
  const _PaletteEditor({required this.name, required this.stops, required this.onOk, this.onDelete});

  @override
  State<_PaletteEditor> createState() => _PaletteEditorState();
}

class _PaletteEditorState extends State<_PaletteEditor> {
  late final _name = TextEditingController(text: widget.name);
  late final List<(TextEditingController, TextEditingController, TextEditingController)> _rows = [
    for (final s in widget.stops)
      (
        TextEditingController(text: '${s[0]}'),
        TextEditingController(text: '${s[1]}'),
        TextEditingController(text: s.length > 2 && s[2] is Map ? '${((s[2]['UV'] as num?) ?? 0) * 100 ~/ 65535}' : '0'),
      ),
  ];

  List<List<dynamic>> get _stops {
    final out = <List<dynamic>>[];
    for (final r in _rows) {
      final pos = (int.tryParse(r.$1.text) ?? 0).clamp(0, 255);
      var hex = r.$2.text.replaceAll('#', '').trim().toLowerCase();
      if (!RegExp(r'^[0-9a-f]{6}$').hasMatch(hex)) hex = '000000';
      final uv = ((int.tryParse(r.$3.text) ?? 0).clamp(0, 100) * 65535 / 100).round();
      out.add([pos, hex, if (uv > 0) {'UV': uv}]);
    }
    out.sort((a, b) => (a[0] as int).compareTo(b[0] as int));
    return out;
  }

  @override
  Widget build(BuildContext context) {
    final preview = [
      for (final s in _stops) ((s[0] as int) / 255, Color(0xFF000000 | int.parse(s[1] as String, radix: 16))),
    ];
    return DialogPanel(
      title: 'PALETTE',
      child: SizedBox(
        width: 420,
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          dialogRow('Name', DialogField(controller: _name, width: 240)),
          const SizedBox(height: 8),
          SizedBox(height: 22, child: PaletteBar(stops: preview.isEmpty ? [(0, Colors.black)] : preview)),
          const SizedBox(height: 8),
          const Text('position 0-255   colour (hex)   UV %', style: dialogText),
          for (var i = 0; i < _rows.length; i++)
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Row(children: [
                DialogField(controller: _rows[i].$1, width: 60, keyboard: TextInputType.number, onSubmitted: (_) => setState(() {})),
                const SizedBox(width: 6),
                DialogField(controller: _rows[i].$2, width: 100, onSubmitted: (_) => setState(() {})),
                const SizedBox(width: 6),
                DialogField(controller: _rows[i].$3, width: 50, keyboard: TextInputType.number),
                const SizedBox(width: 6),
                DialogButton('X', width: 40, height: 34, onTap: _rows.length > 2 ? () => setState(() => _rows.removeAt(i)) : null),
              ]),
            ),
          const SizedBox(height: 8),
          Row(children: [
            DialogButton('ADD STOP',
                width: 110,
                onTap: _rows.length < 16
                    ? () => setState(() => _rows.add((TextEditingController(text: '255'), TextEditingController(text: 'ffffff'), TextEditingController(text: '0'))))
                    : null),
            const SizedBox(width: 6),
            DialogButton('PREVIEW', width: 96, onTap: () => setState(() {})),
            const Spacer(),
            if (widget.onDelete != null)
              DialogButton('DELETE', width: 86, onTap: () {
                Navigator.pop(context);
                widget.onDelete!();
              }),
          ]),
          const SizedBox(height: 10),
          Row(mainAxisAlignment: MainAxisAlignment.end, children: [
            DialogButton('Ok', onTap: () {
              Navigator.pop(context);
              widget.onOk(_name.text.trim().isEmpty ? 'Own' : _name.text.trim(), _stops);
            }),
            const SizedBox(width: 8),
            DialogButton('Cancel', onTap: () => Navigator.pop(context)),
          ]),
        ]),
      ),
    );
  }
}
