// BEAM (DLED2_UX_FLOW.md 2.5, mockup 4.4, R22d): the colour wheel, gobo
// wheels, prism and shutter as named slot buttons (from the GDTF library),
// the beam faders (zoom, focus, iris, frost, rotation ...), and the beam FX
// (4.13). A slot pick sets each selected fixture to its own slot of that
// name. A long press marks slots for the STEPS FX ("steps through").

import 'package:dled_ui/app_button.dart';
import 'package:dled_ui/app_theme.dart';
import 'package:dled_ui/edit_controls.dart';
import 'package:flutter/material.dart';

import '../gdtf/gdtf.dart';
import '../proto/box_client.dart';
import '../proto/show_view.dart';
import '../widgets/fx_panel.dart';
import '../widgets/gobo_icon.dart';
import 'edit_screen.dart';

class BeamScreen extends StatefulWidget {
  final BoxClient client;
  final ProgSender prog;
  const BeamScreen({super.key, required this.client, required this.prog});

  @override
  State<BeamScreen> createState() => _BeamScreenState();
}

const _slotTitles = {
  'Color1': 'COLOUR WHEEL', 'Color2': 'COLOUR WHEEL 2', 'Gobo1': 'GOBO WHEEL', 'Gobo2': 'GOBO WHEEL 2',
  'Prism1': 'PRISM', 'Shutter1': 'SHUTTER', 'Frost1': 'FROST', 'Effects1': 'EFFECTS WHEEL',
};

class _BeamScreenState extends State<BeamScreen> {
  final Map<String, Set<String>> _marked = {}; // attr -> slot names for the STEPS FX
  String _stepsAttr = 'Gobo1';

  BoxClient get c => widget.client;

  @override
  void initState() {
    super.initState();
    c.editing(true);
  }

  @override
  void dispose() {
    c.editing(false);
    super.dispose();
  }

  /// attr -> the slots of the first selected fixture that has them.
  Map<String, (BoxFixture, List<Map>)> _slots(List<int> sel) {
    final out = <String, (BoxFixture, List<Map>)>{};
    for (final s in sel) {
      final f = c.state.fixture(s);
      final sets = (f?.modeInfo['sets'] as Map?) ?? const {};
      for (final e in sets.entries) {
        if (!out.containsKey(e.key) && e.value is List && (e.value as List).isNotEmpty) {
          out['${e.key}'] = (f!, (e.value as List).cast<Map>());
        }
      }
    }
    return out;
  }

  void _pick(List<int> sel, String attr, String name) {
    for (final x in sel) {
      final list = ((c.state.fixture(x)?.modeInfo['sets'] as Map?)?[attr] as List?)?.cast<Map>() ?? const [];
      for (final o in list) {
        if (o['name'] == name) widget.prog.set([x], attr, (o['v'] as num).toInt());
      }
    }
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: c,
        builder: (context, _) {
          final sel = c.state.selection;
          final slots = _slots(sel);
          final faders = c.state
              .attrsOf(sel)
              .where((a) =>
                  a != 'Dimmer' &&
                  a != 'Pan' &&
                  a != 'Tilt' &&
                  !a.startsWith('PositionM') && // the move speed: POSITIONS
                  !a.startsWith('ColorAdd') &&
                  !a.startsWith('ColorSub'))
              .toList();
          final first = sel.isEmpty ? null : c.state.obj('programmer/values/${sel.first}');
          final stepAttrs = [for (final a in const ['Gobo1', 'Color1', 'Prism1']) if (slots.containsKey(a)) a];
          final stepsAttr = stepAttrs.contains(_stepsAttr) ? _stepsAttr : (stepAttrs.isEmpty ? 'Gobo1' : stepAttrs.first);
          final marked = _marked[stepsAttr] ?? const {};
          final stepLevels = [
            for (final o in slots[stepsAttr]?.$2 ?? const <Map>[])
              if (marked.contains(o['name'])) (o['v'] as num).toInt(),
          ];
          return Scaffold(
            backgroundColor: AppColors.background,
            body: SafeArea(
              child: Column(children: [
                AppTopBar(
                  connected: c.connected,
                  left: const [],
                  right: [AppButton('‹', onTap: () => Navigator.of(context).pop())],
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(12, 0, 8, 6),
                  child: Row(children: [
                    const Text('BEAM', style: appHeader),
                    const SizedBox(width: 10),
                    Text(
                        sel.isEmpty
                            ? 'nothing selected'
                            : '${sel.length} selected - slot names and colours come from the fixture library',
                        style: const TextStyle(color: Color(0x61FFFFFF), fontSize: 10)),
                  ]),
                ),
                Expanded(
                  child: ListView(padding: const EdgeInsets.fromLTRB(8, 0, 8, 8), children: [
                    if (slots.isEmpty)
                      const AppPanel(
                        child: SizedBox(
                          height: 60,
                          child: Center(
                            child: Text('No wheels, gobos or prisms with named slots in the selection',
                                style: TextStyle(color: AppColors.header, fontSize: 12)),
                          ),
                        ),
                      ),
                    for (final e in slots.entries) ...[
                      AppPanel(
                        padding: const EdgeInsets.all(6),
                        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                          Text(_slotTitles[e.key] ?? e.key, style: appHeader),
                          const SizedBox(height: 4),
                          Wrap(spacing: 3, runSpacing: 3, children: [
                            for (final o in e.value.$2) _slotButton(sel, e.key, o, first?[e.key]),
                          ]),
                        ]),
                      ),
                      const SizedBox(height: 6),
                    ],
                    if (faders.isNotEmpty)
                      AppPanel(
                        padding: const EdgeInsets.all(6),
                        child: SizedBox(
                          height: 220,
                          child: Row(children: [
                            for (final a in faders)
                              Expanded(
                                child: LedFader(
                                  label: attrLabel(a),
                                  value: (((first?[a] as num?) ?? 0) / 257).toDouble(),
                                  colour: attrColour(a),
                                  onChanged: (v) => widget.prog.set(sel, a, (v * 257).round()),
                                ),
                              ),
                          ]),
                        ),
                      ),
                    const SizedBox(height: 6),
                    SizedBox(
                      height: 230,
                      child: FxPanel(
                        client: c,
                        kind: 'beam',
                        title: 'BEAM FX',
                        fxs: kBeamFxDefs,
                        enabled: sel.isNotEmpty,
                        extra: {'attr': stepsAttr, if (stepLevels.isNotEmpty) 'slots': stepLevels},
                        options: (cur, update) => Wrap(spacing: 8, crossAxisAlignment: WrapCrossAlignment.center, children: [
                          fxOption('Steps through', const [('Gobo1', 'GOBO'), ('Color1', 'WHEEL'), ('Prism1', 'PRISM')],
                              stepsAttr, (v) {
                            setState(() => _stepsAttr = v);
                            update({'attr': v});
                          }),
                          Text(
                              marked.isEmpty
                                  ? 'all slots (long press slots above to choose)'
                                  : 'uses: ${marked.join(', ')}',
                              style: const TextStyle(color: Color(0x80FFFFFF), fontSize: 10)),
                        ]),
                      ),
                    ),
                  ]),
                ),
              ]),
            ),
          );
        },
      );

  Widget _slotButton(List<int> sel, String attr, Map o, dynamic cur) {
    final name = '${o['name']}';
    final lit = cur != null && cur == o['v'];
    final marked = _marked[attr]?.contains(name) ?? false;
    final rgb = o['rgb'];
    return GestureDetector(
      onTap: () => _pick(sel, attr, name),
      onLongPress: () => setState(() {
        final m = _marked.putIfAbsent(attr, () => {});
        m.contains(name) ? m.remove(name) : m.add(name);
      }),
      child: Container(
        width: 112,
        height: 34,
        padding: const EdgeInsets.symmetric(horizontal: 6),
        decoration: BoxDecoration(
          color: lit ? const Color(0xFF34404E) : const Color(0xFF1B232D),
          border: Border.all(
              color: lit ? Colors.white : (marked ? const Color(0xFFFFD740) : const Color(0xFF5A5E66)),
              width: lit || marked ? 2 : 1),
          borderRadius: BorderRadius.circular(6),
        ),
        child: Row(children: [
          if (rgb != null)
            Container(
              width: 12,
              height: 12,
              margin: const EdgeInsets.only(right: 6),
              decoration: BoxDecoration(
                color: Color(0xFF000000 | int.parse('$rgb', radix: 16)),
                border: Border.all(color: Colors.white38),
                shape: BoxShape.circle,
              ),
            ),
          if (GoboIcon.known(o['gobo']))
            Padding(padding: const EdgeInsets.only(right: 6), child: GoboIcon('${o['gobo']}')),
          Expanded(
            child: Text(name, overflow: TextOverflow.ellipsis, style: const TextStyle(color: AppColors.text, fontSize: 11)),
          ),
        ]),
      ),
    );
  }
}
