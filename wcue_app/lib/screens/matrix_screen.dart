// MATRIX (WCUE_UX_FLOW.md 2.3, R100-R110, from PATCH): pixel matrices on
// WCUE LED Nodes, with WLED's settings. The list (ADD, OPEN, RENAME, REMOVE),
// and per matrix the tabs OUTPUTS (node + LED outputs, white mode, power
// limit, gamma), PANELS (2D setup, ledmap.json), TEST (wiring order with the
// numbers), SEGMENTS (WLED segments, may overlap; DRAW on the preview),
// PREVIEW and PATCH AS (one tile or one per segment on the PATCH grid).
// The setup is stored in the show (matrices/<n>); the node firmware comes
// later, so the preview is drawn here from the setup.

import 'dart:convert';
import 'dart:math' as math;

import 'package:wcue_ui/app_button.dart';
import 'package:wcue_ui/app_theme.dart';
import 'package:wcue_ui/dialogs.dart';
import 'package:wcue_ui/option_widgets.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';

import '../proto/box_client.dart';

// WS2812B (5 V) and WS2815 (12 V) first: what the nodes mostly drive. Both are
// WS281x on the wire (800 kHz, GRB); the rest for the odd screen.
// A node's LED outputs 1-4 as wired on the WT32-ETH01 nodes (GPIO16 there
// is the Ethernet chip's power); GPIO12 is a boot strapping pin: the strip's
// data line must not pull it high while the node starts.
const kNodeGpios = [2, 4, 12, 14];

const kLedTypes = ['WS2812B', 'WS2815', 'WS2811', 'SK6812 RGBW', 'WS2814 RGBW', 'WS2805 RGB-CCT', 'APA102'];
const kColourOrders = ['GRB', 'RGB', 'BRG', 'RBG', 'GBR', 'BGR'];
const kWhiteModes = ['none', 'brighter', 'accurate', 'dual', 'max'];
const kMap1d = ['pixels', 'bar', 'arc', 'corner', 'pinwheel'];

/// The matrix's size from its panels.
(int, int) matrixSize(Map<String, dynamic> m) {
  final p = (m['panels'] as Map?) ?? const {};
  int v(String k, int d) => ((p[k] as num?) ?? d).toInt();
  return (v('w', 16) * v('cols', 1), v('h', 16) * v('rows', 1));
}

final _gapMaps = Expando<List<int>>();

/// R104: WLED's 2d-gaps.json as place in wiring order -> LED (-1: no LED, or
/// one kept dark), as the node does.
List<int> _gapMap(List gaps) => _gapMaps[gaps] ??= () {
      var led = 0;
      return [
        for (final g in gaps)
          if ((g as num) < 0) -1 else if (g == 0) (led++, -1).$2 else led++,
      ];
    }();

/// The wiring index of pixel (x, y) (WLED's 2D panel setup: start corner,
/// vertical, serpentine, the same for the panels and inside each panel;
/// a ledmap.json instead, or gaps on top); -1: no LED there.
int wiringIndex(Map<String, dynamic> m, int x, int y) {
  final p0 = (m['panels'] as Map?) ?? const {};
  final full = ((p0['w'] as num?) ?? 16).toInt() * ((p0['cols'] as num?) ?? 1).toInt();
  final ledmap = m['ledmap'];
  if (ledmap is List && ledmap.isNotEmpty) {
    final i = y * full + x;
    return i < ledmap.length ? (ledmap[i] as num).toInt() : -1;
  }
  final idx = _panelIndex(m, x, y);
  final gaps = m['gaps'];
  if (gaps is List && gaps.isNotEmpty) {
    final g = _gapMap(gaps);
    return idx < g.length ? g[idx] : -1;
  }
  return idx;
}

int _panelIndex(Map<String, dynamic> m, int x, int y) {
  final p = (m['panels'] as Map?) ?? const {};
  final w = ((p['w'] as num?) ?? 16).toInt(), h = ((p['h'] as num?) ?? 16).toInt();
  final cols = ((p['cols'] as num?) ?? 1).toInt(), rows = ((p['rows'] as num?) ?? 1).toInt();
  final corner = '${p['corner'] ?? 'tl'}';
  final vertical = p['vertical'] == true, serp = p['serpentine'] == true;
  int order(int cx, int cy, int cw, int chh) {
    if (corner.contains('r')) cx = cw - 1 - cx;
    if (corner.contains('b')) cy = chh - 1 - cy;
    final (major, minor, len) = vertical ? (cx, cy, chh) : (cy, cx, cw);
    final m2 = serp && major.isOdd ? len - 1 - minor : minor;
    return major * len + m2;
  }

  final panel = order(x ~/ w, y ~/ h, cols, rows);
  return panel * w * h + order(x % w, y % h, w, h);
}

class MatrixScreen extends StatefulWidget {
  final BoxClient client;
  const MatrixScreen({super.key, required this.client});

  @override
  State<MatrixScreen> createState() => _MatrixScreenState();
}

class _MatrixScreenState extends State<MatrixScreen> {
  int? _sel;
  BoxClient get c => widget.client;

  @override
  void dispose() {
    c.subscribe();  // the selected matrix's live view
    super.dispose();
  }

  List<int> get _ids => [for (final k in c.state.obj('matrices').keys) if (int.tryParse(k) != null) int.parse(k)]..sort();

  void _add() {
    var n = 1;
    while (c.state.get('matrices/$n') != null) {
      n++;
    }
    c.set('matrices/$n', {
      'name': 'Matrix $n',
      'node': '',
      'outputs': [
        {'gpio': kNodeGpios[0], 'type': 'WS2812B', 'order': 'GRB', 'count': 256}
      ],
      'panels': {'w': 16, 'h': 16, 'cols': 1, 'rows': 1, 'corner': 'tl', 'vertical': false, 'serpentine': true},
      'white': 'accurate',
      'mA': 55,
      'maxmA': 5000,
      'gamma': true,
      'segments': [
        {'x0': 0, 'y0': 0, 'x1': 16, 'y1': 16, 'on': true}
      ],
    });
    setState(() => _sel = n);
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: c,
        builder: (context, _) {
          final ids = _ids;
          final has = _sel != null && ids.contains(_sel);
          final name = has ? '${c.state.get('matrices/$_sel/name') ?? 'MATRIX $_sel'}' : '';
          return Scaffold(
            backgroundColor: AppColors.background,
            body: SafeArea(
              child: Column(children: [
                AppTopBar(
                  connected: c.connected,
                  left: [AppButton('PATCH', lit: true, onTap: () => Navigator.of(context).pop())],
                  right: [AppButton('‹', width: 44, onTap: () => Navigator.of(context).pop())],
                ),
                Expanded(
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(8, 0, 8, 8),
                    child: Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                      Expanded(
                        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                          optHead('MATRICES'),
                          ConstrainedBox(
                            constraints: const BoxConstraints(maxHeight: 330),
                            child: SingleChildScrollView(
                              child: OptList(
                                empty: optNote('No matrices yet: ADD makes one (a pixel screen on a WCUE LED node).'),
                                rows: ids.isEmpty
                                    ? const []
                                    : [
                                        const OptRow([
                                          OptCell('NAME', 4),
                                          OptCell('NODE', 3),
                                          OptCell('SIZE', 2),
                                          OptCell('PATCHED', 2),
                                          OptCell('STATUS', 2),
                                        ], header: true),
                                        for (final n in ids) _row(n),
                                      ],
                              ),
                            ),
                          ),
                          if (has) ...[
                            optHead('$name - LIVE', top: 10),
                            Expanded(
                              child: AppPanel(
                                child: Builder(builder: (_) {
                                  final live = c.views[_sel!];
                                  return live != null
                                      ? CustomPaint(size: Size.infinite, painter: _ViewPainter(live.$1, live.$2, live.$3))
                                      : _MatrixPreview(matrix: c.state.obj('matrices/$_sel'), segmentsOnly: true);
                                }),
                              ),
                            ),
                          ] else
                            const Spacer(),
                          const SizedBox(height: 6),
                          const Text(
                              'Matrices are used less, so they live here and not on the main pages. Each one plays like a fixture once it is patched (PATCH AS).',
                              style: TextStyle(color: Color(0x61FFFFFF), fontSize: 10)),
                        ]),
                      ),
                      const SizedBox(width: 8),
                      FunctionColumn(groups: [
                        [
                          fnButton('ADD', _add),
                          fnButton('OPEN', has ? () => _open(_sel!) : null),
                          fnButton(
                              'RENAME',
                              has
                                  ? () => showDialog<void>(
                                        context: context,
                                        builder: (_) => NameDialog(
                                          title: 'RENAME MATRIX',
                                          initial: name,
                                          onOk: (v) => c.set('matrices/$_sel', {'name': v}),
                                        ),
                                      )
                                  : null),
                          fnButton('REMOVE', has ? () => _remove(_sel!) : null),
                        ],
                        [
                          fnButton(
                              'IDENTIFY',
                              has && '${c.state.get('matrices/$_sel/node') ?? ''}'.isNotEmpty
                                  ? () => c.send({'t': 'box', 'do': 'identify', 'matrix': _sel})
                                  : null),
                        ],
                      ]),
                    ]),
                  ),
                ),
              ]),
            ),
          );
        },
      );

  void _remove(int n) {
    // its tiles leave the PATCH grid too
    c.state.obj('fixtures').forEach((k, v) {
      if (v is Map && v['matrix'] == n) c.del('fixtures/$k');
    });
    c.del('matrices/$n');
    setState(() => _sel = null);
  }

  Future<void> _open(int n) async {
    await Navigator.of(context).push(MaterialPageRoute(builder: (_) => MatrixEditScreen(client: c, matrix: n)));
    if (mounted && _sel != null) c.subscribe(view: 'matrices/$_sel');  // the list's live view again
  }

  /// PATCHED: how the matrix is on the PATCH grid.
  String _patched(int n) {
    final tiles = [for (final f in c.state.obj('fixtures').values) if (f is Map && f['matrix'] == n) f];
    if (tiles.isEmpty) return 'not patched';
    final segs = tiles.where((f) => (f['seg'] as num? ?? 0) > 0).length;
    return segs > 0 ? '$segs segm.' : '${tiles.length} tile${tiles.length == 1 ? '' : 's'}';
  }

  Widget _row(int n) {
    final m = c.state.obj('matrices/$n');
    final (w, h) = matrixSize(m);
    final node = '${m['node'] ?? ''}';
    final online = node.isNotEmpty && c.state.get('nodes/$node/online') == true;
    return OptRow(
      [
        OptCell('${m['name'] ?? 'Matrix $n'}', 4),
        OptCell(node.isEmpty ? 'no node yet' : '${c.state.get('box/nodeNames/$node') ?? node}', 3),
        OptCell('$w x $h', 2),
        OptCell(_patched(n), 2),
        OptCell.widget(
            Text(node.isEmpty ? '-' : (online ? '${c.state.get('nodes/$node/fps') ?? '-'} fps' : 'offline'),
                style: TextStyle(color: online || node.isEmpty ? (_sel == n ? const Color(0xFF1A1A1A) : AppColors.text) : optDotWarn, fontSize: 14)),
            2),
      ],
      selected: _sel == n,
      onTap: () {
        setState(() => _sel = n);
        c.subscribe(view: 'matrices/$n');  // its live view under the list
      },
      onDoubleTap: () => _open(n),
    );
  }
}

// --- one matrix -------------------------------------------------------------------------

class MatrixEditScreen extends StatefulWidget {
  final BoxClient client;
  final int matrix;
  const MatrixEditScreen({super.key, required this.client, required this.matrix});

  @override
  State<MatrixEditScreen> createState() => _MatrixEditScreenState();
}

class _MatrixEditScreenState extends State<MatrixEditScreen> {
  @override
  void initState() {
    super.initState();
    widget.client.subscribe(view: 'matrices/${widget.matrix}'); // the node's live view (R108)
  }

  @override
  void dispose() {
    widget.client.subscribe();
    super.dispose();
  }

  String _tab = 'outputs';
  int _seg = 0;
  String _testMode = 'off';  // TEST: what the node shows
  bool _draw = false;
  Offset? _drawFrom, _drawTo;
  String _note = '';

  BoxClient get c => widget.client;
  String get path => 'matrices/${widget.matrix}';
  Map<String, dynamic> get m => c.state.obj(path);

  void _set(Map<String, dynamic> v) => c.set(path, v);

  int _out = 0;  // OUTPUTS: the chosen LED output

  static const _tabs = [
    ('outputs', 'OUTPUTS'),
    ('panels', 'PANELS'),
    ('test', 'TEST'),
    ('segments', 'SEGMENTS'),
    ('preview', 'PREVIEW'),
    ('patchas', 'PATCH AS'),
  ];

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: c,
        builder: (context, _) {
          if (c.state.get(path) == null) return const Scaffold(backgroundColor: AppColors.background);
          final (w, h) = matrixSize(m);
          final i = _tabs.indexWhere((t) => t.$1 == _tab);
          return Scaffold(
            backgroundColor: AppColors.background,
            body: SafeArea(
              child: Column(children: [
                AppTopBar(
                  connected: c.connected,
                  left: [AppButton('PATCH', lit: true, onTap: () => Navigator.of(context).pop())],
                  right: [AppButton('‹', width: 44, onTap: () => Navigator.of(context).pop())],
                ),
                // the screen's name, and its pages on the row below the top bar
                Padding(
                  padding: const EdgeInsets.fromLTRB(8, 0, 8, 6),
                  child: Row(children: [
                    Expanded(
                      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                        Text('${m['name'] ?? 'MATRIX ${widget.matrix}'}'.toUpperCase(),
                            overflow: TextOverflow.ellipsis, style: appHeader),
                        Text(_note.isNotEmpty ? _note : '$w x $h = ${w * h} px',
                            style: TextStyle(color: _note.isNotEmpty ? const Color(0xFFFF5050) : const Color(0x80FFFFFF), fontSize: 11)),
                      ]),
                    ),
                    AppButtonGroup(children: [
                      for (final (id, l) in _tabs)
                        AppButton(l, width: 78, lit: _tab == id, onTap: () => setState(() => _tab = id)),
                    ]),
                  ]),
                ),
                Expanded(
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(8, 0, 8, 0),
                    child: switch (_tab) {
                      'panels' => _panels(),
                      'test' => _test(),
                      'segments' => _segments(),
                      'preview' => _previewTab(),
                      'patchas' => _patchAs(),
                      _ => _outputs(),
                    },
                  ),
                ),
                // NEXT: the pages in order, as a set-up wizard; DONE on the last
                Padding(
                  padding: const EdgeInsets.all(8),
                  child: Align(
                    alignment: Alignment.centerRight,
                    child: i < _tabs.length - 1
                        ? DialogButton('NEXT', onTap: () => setState(() => _tab = _tabs[i + 1].$1))
                        : DialogButton('DONE', onTap: () => Navigator.of(context).pop()),
                  ),
                ),
              ]),
            ),
          );
        },
      );

  // --- OUTPUTS ---------------------------------------------------------------------

  Widget _outputs() {
    final nodes = c.state.obj('nodes');
    final node = '${m['node'] ?? ''}';
    final outs = [for (final o in (m['outputs'] as List?) ?? const []) (o as Map).cast<String, dynamic>()];
    if (_out >= outs.length) _out = outs.isEmpty ? 0 : outs.length - 1;
    void setOut(int i, String k, dynamic v) {
      final list = [for (final o in outs) Map<String, dynamic>.of(o)];
      list[i][k] = v;
      _set({'outputs': list});
    }

    final (w, h) = matrixSize(m);
    final total = outs.fold<int>(0, (a, o) => a + ((o['count'] as num?) ?? 0).toInt());
    final maxmA = ((m['maxmA'] as num?) ?? 5000).toInt();
    final nodeName = node.isEmpty ? '' : '${c.state.get('box/nodeNames/$node') ?? node}';
    return ListView(children: [
      optHead('NODE'),
      OptList(rows: [
        for (final e in nodes.entries)
          Builder(builder: (_) {
            final n = (e.value as Map?) ?? const {};
            final online = n['online'] == true;
            return OptRow(
              [
                OptCell('${c.state.get('box/nodeNames/${e.key}') ?? e.key}', 4),
                OptCell('${n['ip'] ?? '-'}', 3),
                OptCell('${n['link'] ?? '-'}', 2),
                OptCell('${n['fw'] ?? '-'}', 2),
              ],
              leading: optDot(online ? optDotOn : optDotOff),
              selected: node == e.key,
              onTap: () => _set({'node': e.key}),
            );
          }),
        OptRow(const [OptCell('not connected yet (set up offline)', 11)],
            leading: optDot(optDotOff), selected: node.isEmpty, onTap: () => _set({'node': ''})),
      ]),
      Row(crossAxisAlignment: CrossAxisAlignment.end, children: [
        Expanded(child: optHead(node.isEmpty ? 'LED OUTPUTS' : 'LED OUTPUTS ON ${nodeName.toUpperCase()}', top: 10)),
        Padding(
          padding: const EdgeInsets.only(bottom: 6),
          child: AppButtonGroup(children: [
            AppButton('ADD\nOUTPUT', width: 104, height: 40, onTap: outs.length < 4
                ? () {
                    _out = outs.length;
                    _set({'outputs': [...outs, {'gpio': kNodeGpios[outs.length % 4], 'type': 'WS2812B', 'order': 'GRB', 'count': 0}]});
                  }
                : null),
            AppButton('REMOVE', width: 104, height: 40,
                onTap: outs.isEmpty ? null : () => _set({'outputs': [...outs]..removeAt(_out)})),
          ]),
        ),
      ]),
      OptList(
        empty: optNote('No LED outputs: ADD OUTPUT.'),
        rows: outs.isEmpty
            ? const []
            : [
                const OptRow([
                  OptCell('OUT', 2),
                  OptCell('GPIO', 2),
                  OptCell('LED TYPE', 4),
                  OptCell('ORDER', 2),
                  OptCell('PIXELS', 2),
                  OptCell('START', 2),
                ], header: true),
                for (var i = 0; i < outs.length; i++)
                  OptRow(
                    [
                      OptCell('${i + 1}', 2),
                      OptCell.widget(_val('GPIO', outs[i]['gpio'], (v) => setOut(i, 'gpio', v), max: 48, width: 60), 2),
                      OptCell.widget(_choice(kLedTypes, '${outs[i]['type'] ?? 'WS2812B'}', (v) => setOut(i, 'type', v), 150), 4),
                      OptCell.widget(_choice(kColourOrders, '${outs[i]['order'] ?? 'GRB'}', (v) => setOut(i, 'order', v), 70), 2),
                      OptCell.widget(_val('PIXELS', outs[i]['count'], (v) => setOut(i, 'count', v), max: 4096, width: 70), 2),
                      OptCell('${outs.take(i).fold<int>(0, (a, o) => a + ((o['count'] as num?) ?? 0).toInt())}', 2),
                    ],
                    selected: _out == i,
                    onTap: () => setState(() => _out = i),
                  ),
              ],
      ),
      Padding(
        padding: const EdgeInsets.fromLTRB(12, 6, 8, 0),
        child: optNote('$total of ${w * h} pixels on ${outs.length} output${outs.length == 1 ? '' : 's'}'
            '${total == w * h ? '' : ' - the panels have ${w * h}'}'),
      ),
      if (outs.isNotEmpty && outs[_out]['type'] == 'APA102')
        optSetting('Clock GPIO', [
          _val('CLOCK GPIO', outs[_out]['clock'] ?? -1, (v) => setOut(_out, 'clock', v), max: 48, width: 60),
          optNote('output ${_out + 1} (APA102 has a clock line)'),
        ]),
      optHead('COLOUR AND POWER', top: 10),
      optSettings([
        optSetting('White', [
          OptSegments(
            options: [for (final wm in kWhiteModes) (wm, wm == 'none' ? 'MANUAL' : wm.toUpperCase())],
            current: '${m['white'] ?? 'accurate'}',
            onPick: (v) => _set({'white': v}),
          ),
        ]),
        optSetting('Power limit', [
          _val('mA PER LED', m['mA'] ?? 55, (v) => _set({'mA': v}), max: 255, width: 130, unit: ' mA / LED'),
          _val('SUPPLY mA', maxmA > 0 ? maxmA : ((m['lastMaxmA'] as num?) ?? 5000), (v) => _set({'maxmA': v}),
              max: 65000, width: 160, unit: ' mA supply'),
          optCheck(
              maxmA > 0,
              (on) => _set({
                    'maxmA': on ? ((m['lastMaxmA'] as num?) ?? 5000) : 0,
                    'lastMaxmA': maxmA > 0 ? maxmA : m['lastMaxmA'],
                  })),
          optNote('on'),
        ]),
        optSetting('Gamma', [
          optCheck(m['gamma'] != false, (v) => _set({'gamma': v})),
          optNote('Brightness'),
          _val('BRIGHTNESS (0-255)', m['bri'] ?? 255, (v) => _set({'bri': v}), max: 255, width: 80),
        ]),
        if (node.isNotEmpty)
          optSetting('Art-Net in', [
            optCheck(m['streamIn'] is Map, (v) => _set({'streamIn': v ? {'universe': 10} : null})),
            if (m['streamIn'] is Map) ...[
              optNote('from universe'),
              _val('FROM UNIVERSE', (m['streamIn'] as Map)['universe'] ?? 10, (v) => _set({'streamIn': {'universe': v}}),
                  max: 32767, width: 80),
            ],
          ]),
        if (node.isNotEmpty)
          optSetting('', [
            optNote('The node shows a DDP stream (MADRIX, Resolume, xLights) while one comes in; Art-Net only with Art-Net in on, '
                'on universes above the box\'s DMX out (its universes 1-4 go out as Art-Net 0-3).'),
          ]),
      ]),
      const SizedBox(height: 8),
    ]);
  }

  // --- PANELS ---------------------------------------------------------------------

  Widget _panels() {
    final p = ((m['panels'] as Map?) ?? const {}).cast<String, dynamic>();
    void setP(String k, dynamic v) => _set({'panels': {...p, k: v}});
    final ledmap = (m['ledmap'] as List?)?.length;
    final gaps = m['gaps'] as List?;
    final (w, h) = matrixSize(m);
    final total = ((m['outputs'] as List?) ?? const []).fold<int>(0, (a, o) => a + (((o as Map)['count'] as num?) ?? 0).toInt());
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      optSettings([
        optSetting('Panel size', [
          _val('PANEL WIDTH', p['w'] ?? 16, (v) => setP('w', v), max: 256, width: 70),
          optNote('x'),
          _val('PANEL HEIGHT', p['h'] ?? 16, (v) => setP('h', v), max: 256, width: 70),
          optNote('Panels'),
          _val('PANELS ACROSS', p['cols'] ?? 1, (v) => setP('cols', v), max: 16, width: 60),
          optNote('across'),
          _val('PANELS DOWN', p['rows'] ?? 1, (v) => setP('rows', v), max: 16, width: 60),
          optNote('down'),
        ]),
        optSetting('First LED', [
          OptSegments(
            options: const [('tl', 'TOP LEFT'), ('tr', 'TOP RIGHT'), ('bl', 'BOTTOM LEFT'), ('br', 'BOTTOM RIGHT')],
            current: '${p['corner'] ?? 'tl'}',
            onPick: (v) => setP('corner', v),
          ),
        ]),
        optSetting('Serpentine', [
          optCheck(p['serpentine'] == true, (v) => setP('serpentine', v)),
          optNote('Vertical'),
          optCheck(p['vertical'] == true, (v) => setP('vertical', v)),
        ]),
        optSetting('Custom map', [
          AppButtonGroup(children: [
            AppButton('IMPORT\nLEDMAP', width: 104, height: 40, onTap: _importLedmap),
            AppButton('REMOVE', width: 104, height: 40, onTap: ledmap == null ? null : () => _set({'ledmap': null})),
          ]),
          optNote(ledmap == null ? 'none: the panels above' : 'ledmap.json with $ledmap entries'),
        ]),
        optSetting('Gaps', [
          AppButtonGroup(children: [
            AppButton('IMPORT\nGAPS', width: 104, height: 40, onTap: _importGaps),
            AppButton('REMOVE', width: 104, height: 40, onTap: gaps == null ? null : () => _set({'gaps': null})),
          ]),
          optNote(gaps == null
              ? 'none: an LED in every place'
              : '2d-gaps.json: ${gaps.where((g) => g == -1).length} places without an LED, ${gaps.where((g) => g == 0).length} kept dark'),
        ]),
        optSetting('', [
          Text('Matrix $w x $h = ${w * h} px - ${total == w * h ? 'matches the outputs' : 'the outputs have $total'}',
              style: TextStyle(color: total == w * h ? AppColors.header : const Color(0xFFFFD740), fontSize: 13)),
        ]),
      ]),
      optHead('THE WIRING (numbers in data order)', top: 10),
      Expanded(child: AppPanel(child: _MatrixPreview(matrix: m, numbers: true))),
    ]);
  }

  Future<void> _importLedmap() async {
    final r = await FilePicker.platform.pickFiles(type: FileType.custom, allowedExtensions: ['json'], withData: true);
    final bytes = r?.files.single.bytes;
    if (bytes == null) return;
    try {
      final j = jsonDecode(utf8.decode(bytes));
      final map = (j is Map ? j['map'] : j) as List;
      final upd = <String, dynamic>{'ledmap': [for (final v in map) (v as num).toInt()]};
      if (j is Map && j['width'] is num && j['height'] is num) {
        upd['panels'] = {...((m['panels'] as Map?) ?? const {}), 'w': j['width'], 'h': j['height'], 'cols': 1, 'rows': 1};
      }
      final reply = await c.set(path, upd);
      setState(() => _note = reply.ok ? '' : 'ledmap: ${reply.code}');
    } catch (_) {
      setState(() => _note = 'not a WLED ledmap.json');
    }
  }

  Future<void> _importGaps() async {
    final r = await FilePicker.platform.pickFiles(type: FileType.custom, allowedExtensions: ['json'], withData: true);
    final bytes = r?.files.single.bytes;
    if (bytes == null) return;
    try {
      final j = jsonDecode(utf8.decode(bytes)) as List;
      final reply = await c.set(path, {'gaps': [for (final v in j) ((v as num).toInt()).clamp(-1, 1)]});
      setState(() => _note = reply.ok ? '' : 'gaps: ${reply.code}');
    } catch (_) {
      setState(() => _note = 'not a WLED 2d-gaps.json');
    }
  }

  // --- TEST -------------------------------------------------------------------------

  Widget _test() {
    final hasNode = '${m['node'] ?? ''}'.isNotEmpty;
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Row(crossAxisAlignment: CrossAxisAlignment.end, children: [
        Expanded(child: optHead('TEST: WIRING ORDER')),
        Padding(
          padding: const EdgeInsets.only(bottom: 6),
          child: AppButtonGroup(children: [
            for (final (id, l) in const [('off', 'OFF'), ('order', 'DATA\nORDER'), ('corners', 'CORNERS'), ('panels', 'PANEL\nNUMBERS')])
              AppButton(l,
                  width: 104,
                  height: 40,
                  lit: _testMode == id,
                  onTap: hasNode
                      ? () {
                          setState(() => _testMode = id);
                          c.send({'t': 'box', 'do': 'test', 'matrix': widget.matrix, 'mode': id});
                        }
                      : null),
          ]),
        ),
      ]),
      Expanded(
        child: AppPanel(
          child: _MatrixPreview(
              matrix: m, numbers: _testMode != 'panels', path: _testMode != 'panels', panels: _testMode == 'panels'),
        ),
      ),
      const SizedBox(height: 6),
      optNote(hasNode
          ? 'On the node: DATA ORDER lights the pixels one by one in this order, CORNERS the 4 corners (red, green, blue, white), '
              'PANEL NUMBERS each panel in turn. If the screen shows another order, change First LED / Serpentine / Vertical (PANELS) until they match.'
          : 'The test runs on the node: choose one on OUTPUTS.'),
    ]);
  }

  // --- SEGMENTS -------------------------------------------------------------------

  List<Map<String, dynamic>> get _segs => [for (final s in (m['segments'] as List?) ?? const []) (s as Map).cast<String, dynamic>()];

  void _setSegs(List<Map<String, dynamic>> s) => _set({'segments': s});

  Widget _segments() {
    final segs = _segs;
    final (w, h) = matrixSize(m);
    if (_seg >= segs.length) _seg = segs.isEmpty ? 0 : segs.length - 1;
    void setSeg(String k, dynamic v) {
      final list = [for (final s in segs) Map<String, dynamic>.of(s)];
      list[_seg][k] = v;
      _setSegs(list);
    }

    void split(int n) {
      final list = <Map<String, dynamic>>[];
      for (var i = 0; i < n; i++) {
        if (n == 2) {
          list.add({'x0': i * w ~/ 2, 'y0': 0, 'x1': (i + 1) * w ~/ 2, 'y1': h, 'on': true});
        } else {
          list.add({'x0': (i % 2) * w ~/ 2, 'y0': (i ~/ 2) * h ~/ 2, 'x1': (i % 2 + 1) * w ~/ 2, 'y1': (i ~/ 2 + 1) * h ~/ 2, 'on': true});
        }
      }
      _seg = 0;
      _setSegs(list);
    }

    int n(Map s, String k, int d) => ((s[k] as num?) ?? d).toInt();
    String opts(Map s) => [
          if (s['on'] == false) 'off',
          if (s['reverse'] == true) 'reverse X',
          if (s['reverseY'] == true) 'reverse Y',
          if (s['mirror'] == true) 'mirror X',
          if (s['mirrorY'] == true) 'mirror Y',
          if (s['transpose'] == true) 'transpose',
          if (s['freeze'] == true) 'freeze',
        ].join(', ').ifEmptyDash;
    final s = segs.isEmpty ? <String, dynamic>{} : segs[_seg];
    final segName = '${s['name'] ?? ''}';

    // the preview, where DRAW makes a segment
    final canvas = LayoutBuilder(builder: (context, box) {
      final cell = math.min(box.maxWidth / w, box.maxHeight / h);
      Offset toCell(Offset o) => Offset((o.dx / cell).clamp(0, w.toDouble()), (o.dy / cell).clamp(0, h.toDouble()));
      return GestureDetector(
        onPanStart: _draw ? (d) => setState(() => _drawFrom = _drawTo = toCell(d.localPosition)) : null,
        onPanUpdate: _draw ? (d) => setState(() => _drawTo = toCell(d.localPosition)) : null,
        onPanEnd: _draw
            ? (_) {
                final a = _drawFrom!, b = _drawTo!;
                final seg = {
                  'x0': math.min(a.dx, b.dx).floor(),
                  'y0': math.min(a.dy, b.dy).floor(),
                  'x1': math.max(a.dx, b.dx).ceil(),
                  'y1': math.max(a.dy, b.dy).ceil(),
                  'on': true,
                };
                setState(() {
                  _drawFrom = _drawTo = null;
                  _draw = false;
                  _seg = segs.length;
                });
                if (seg['x1'] as int > (seg['x0'] as int) && seg['y1'] as int > (seg['y0'] as int)) _setSegs([...segs, seg]);
              }
            : null,
        child: Align(
          alignment: Alignment.topLeft,
          child: SizedBox(
            width: cell * w,
            height: cell * h,
            child: _MatrixPreview(
              matrix: m,
              segmentsOnly: true,
              highlight: _seg,
              drawing: _drawFrom == null ? null : Rect.fromPoints(_drawFrom!, _drawTo!),
            ),
          ),
        ),
      );
    });

    return ListView(children: [
      SizedBox(
        height: 300,
        child: Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Expanded(child: AppPanel(padding: const EdgeInsets.all(4), child: canvas)),
          const SizedBox(width: 8),
          FunctionColumn(
            top: 0,
            hint: 'DRAW: drag on the preview',
            groups: [
              [
                fnButton('DRAW', () => setState(() => _draw = !_draw), lit: _draw),
                fnButton('ADD', () {
                  _seg = segs.length;
                  _setSegs([...segs, {'x0': 0, 'y0': 0, 'x1': w, 'y1': h, 'on': true}]);
                }),
                fnButton('REMOVE', segs.length > 1 ? () => _setSegs([...segs]..removeAt(_seg)) : null),
                fnButton('SPLIT 2', () => split(2)),
                fnButton('SPLIT 4', () => split(4)),
              ],
            ],
          ),
        ]),
      ),
      Padding(
        padding: const EdgeInsets.fromLTRB(4, 6, 4, 8),
        child: optNote('DRAW: drag a rectangle on the preview to make a segment. Segments may overlap, as in WLED: the later one draws on top.'),
      ),
      OptList(rows: [
        const OptRow([
          OptCell('ID', 1),
          OptCell('NAME', 3),
          OptCell('X', 2),
          OptCell('Y', 2),
          OptCell('GROUP', 1),
          OptCell('OPTIONS', 3),
        ], header: true),
        for (var i = 0; i < segs.length; i++)
          OptRow(
            [
              OptCell('${i + 1}', 1),
              OptCell('${segs[i]['name'] ?? ''}'.ifEmptyDash, 3),
              OptCell('${n(segs[i], 'x0', 0)} - ${n(segs[i], 'x1', w) - 1}', 2),
              OptCell('${n(segs[i], 'y0', 0)} - ${n(segs[i], 'y1', h) - 1}', 2),
              OptCell('${n(segs[i], 'grouping', 1)}', 1),
              OptCell(opts(segs[i]), 3),
            ],
            selected: i == _seg,
            onTap: () => setState(() => _seg = i),
          ),
      ]),
      if (segs.isNotEmpty) ...[
        optHead('SEGMENT ${_seg + 1}${segName.isEmpty ? '' : ' ${segName.toUpperCase()}'} (as WLED segments)', top: 10),
        optSettings([
          optSetting('Name', [
            OptValue(segName.ifEmptyDash, width: 160, onTap: () => showDialog<void>(
                  context: context,
                  builder: (_) => NameDialog(title: 'SEGMENT NAME', initial: segName, onOk: (v) => setSeg('name', v.trim())),
                )),
            optNote('On'),
            optCheck(s['on'] != false, (v) => setSeg('on', v)),
            optNote('Freeze'),
            optCheck(s['freeze'] == true, (v) => setSeg('freeze', v)),
          ]),
          optSetting('X from / to', [
            _val('X FROM', n(s, 'x0', 0), (v) => setSeg('x0', v), max: w - 1, width: 60),
            _val('X TO', n(s, 'x1', w) - 1, (v) => setSeg('x1', v + 1), max: w - 1, width: 60),
            optNote('Y from / to'),
            _val('Y FROM', n(s, 'y0', 0), (v) => setSeg('y0', v), max: h - 1, width: 60),
            _val('Y TO', n(s, 'y1', h) - 1, (v) => setSeg('y1', v + 1), max: h - 1, width: 60),
          ]),
          optSetting('Grouping', [
            _val('GROUPING', n(s, 'grouping', 1), (v) => setSeg('grouping', v), max: 255, width: 60),
            optNote('Spacing'),
            _val('SPACING', n(s, 'spacing', 0), (v) => setSeg('spacing', v), max: 255, width: 60),
            optNote('Offset'),
            _val('OFFSET', n(s, 'offset', 0), (v) => setSeg('offset', v), max: 4096, width: 60),
            optNote('Brightness'),
            _val('BRIGHTNESS %', n(s, 'bri', 100), (v) => setSeg('bri', v), max: 100, width: 70, unit: ' %'),
          ]),
          optSetting('Reverse', [
            optCheck(s['reverse'] == true, (v) => setSeg('reverse', v)),
            optNote('X'),
            optCheck(s['reverseY'] == true, (v) => setSeg('reverseY', v)),
            optNote('Y'),
            const SizedBox(width: 8),
            optNote('Mirror'),
            optCheck(s['mirror'] == true, (v) => setSeg('mirror', v)),
            optNote('X'),
            optCheck(s['mirrorY'] == true, (v) => setSeg('mirrorY', v)),
            optNote('Y'),
            const SizedBox(width: 8),
            optNote('Transpose'),
            optCheck(s['transpose'] == true, (v) => setSeg('transpose', v)),
          ]),
          optSetting('1D effects', [
            OptSegments(
              options: [for (final k in kMap1d) (k, k.toUpperCase())],
              current: '${s['map1d'] ?? 'pixels'}',
              onPick: (v) => setSeg('map1d', v),
            ),
          ]),
        ]),
      ],
      const SizedBox(height: 8),
    ]);
  }

  // --- PREVIEW ----------------------------------------------------------------------

  Widget _previewTab() {
    final node = '${m['node'] ?? ''}';
    final online = node.isNotEmpty && c.state.get('nodes/$node/online') == true;
    final live = c.views[widget.matrix];
    final n = c.state.obj('nodes/$node');
    return AppPanel(
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text(
            online
                ? 'LIVE from $node: ${n['fps'] ?? '-'} fps, clock ${n['offset'] ?? '-'} ms, ${n['ma'] ?? '-'} mA${n['limited'] == true ? ' (power limited)' : ''}'
                : 'The live view comes from the node (R108); ${node.isEmpty ? 'no node set (OUTPUTS)' : 'node $node is offline'}: the segments are shown.',
            style: const TextStyle(color: AppColors.header, fontSize: 12)),
        const SizedBox(height: 6),
        Expanded(
          child: online && live != null
              ? CustomPaint(size: Size.infinite, painter: _ViewPainter(live.$1, live.$2, live.$3))
              : _MatrixPreview(matrix: m, segmentsOnly: true),
        ),
      ]),
    );
  }

  // --- PATCH AS -----------------------------------------------------------------------

  Widget _patchAs() {
    final pa = ((m['patchAs'] as Map?) ?? const {}).cast<String, dynamic>();
    final mode = '${pa['mode'] ?? 'one'}';
    final segs = _segs;
    final count = mode == 'one' ? 1 : segs.length;
    final tiles = <int>[];
    c.state.obj('fixtures').forEach((k, v) {
      if (v is Map && v['matrix'] == widget.matrix) tiles.add(int.parse(k));
    });
    tiles.sort();
    int freeRun(int from) {
      for (var s = from < 1 ? 1 : from;; s++) {
        var ok = true;
        for (var i = 0; i < count; i++) {
          final f = c.state.get('fixtures/${s + i}');
          if (f is Map && !(f['matrix'] == widget.matrix) && '${f['type'] ?? ''}'.isNotEmpty) {
            ok = false;
            break;
          }
        }
        if (ok) return s;
      }
    }

    final wanted = ((pa['first'] as num?) ?? (tiles.isEmpty ? freeRun(1) : tiles.first)).toInt();
    final first = freeRun(wanted);
    final name = '${m['name'] ?? 'Matrix'}';
    final (w, h) = matrixSize(m);
    String segLabel(int i) =>
        i < segs.length && '${segs[i]['name'] ?? ''}'.isNotEmpty ? '${segs[i]['name']}' : 'segment ${i + 1}';

    // a tile as on the PATCH grid (blue rim: MATRIX)
    Widget tile(String top, String info) => Container(
          width: 92,
          height: 74,
          padding: const EdgeInsets.fromLTRB(5, 3, 5, 3),
          decoration: BoxDecoration(
            color: AppColors.panel,
            border: Border.all(color: const Color(0xFF29B6F6)),
            borderRadius: BorderRadius.circular(4),
          ),
          child: Column(children: [
            Text(top, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(color: Color(0xB3FFFFFF), fontSize: 13)),
            Expanded(
              child: Align(
                alignment: Alignment.topLeft,
                child: Text(info, style: const TextStyle(color: Color(0x8AFFFFFF), fontSize: 9)),
              ),
            ),
            const Align(
              alignment: Alignment.centerLeft,
              child: Text('MATRIX', style: TextStyle(color: Color(0xFF29B6F6), fontSize: 10)),
            ),
          ]),
        );
    Widget choice(String id, String title, List<Widget> tiles, String text) => Expanded(
          child: GestureDetector(
            onTap: () => _set({'patchAs': {...pa, 'mode': id}}),
            child: Container(
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: mode == id ? const Color(0xFF243040) : AppColors.panel,
                border: Border.all(color: mode == id ? Colors.white : const Color(0xFF5A5E66), width: mode == id ? 2.5 : 1),
                borderRadius: BorderRadius.circular(8),
              ),
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(title, style: const TextStyle(color: Colors.white, fontSize: 15)),
                const SizedBox(height: 10),
                SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: Row(children: [
                    for (final t in tiles) Padding(padding: const EdgeInsets.only(right: 4), child: t),
                  ]),
                ),
                const SizedBox(height: 10),
                optNote(text),
              ]),
            ),
          ),
        );

    return ListView(children: [
      optHead('HOW DOES ${name.toUpperCase()} LAND ON THE PATCH GRID?'),
      IntrinsicHeight(
        child: Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          choice('one', 'ONE TILE', [tile('$first $name', '$w x $h')],
              'The whole screen is one fixture: one look at a time, segments are only used inside the look.'),
          const SizedBox(width: 10),
          choice('segments', 'ONE TILE PER SEGMENT', [
            for (var i = 0; i < segs.length && i < 6; i++) tile('${first + i} $name ${i + 1}', segLabel(i).toUpperCase()),
          ], 'Each segment is its own fixture (like WLED sections): own look, own cue, own playback.'),
        ]),
      ),
      const SizedBox(height: 12),
      optSettings([
        optSetting('First slot', [
          _val('FIRST SLOT', wanted, (v) => _set({'patchAs': {...pa, 'first': v}}), max: 9999, width: 80),
          Text(first == wanted ? '$count slot${count == 1 ? '' : 's'} from $first: free' : 'slots $wanted+ are taken: from $first instead',
              style: TextStyle(color: first == wanted ? AppColors.header : const Color(0xFFFFD740), fontSize: 12)),
        ]),
        optSetting('In layout', [
          optCheck(pa['layout'] != false, (v) => _set({'patchAs': {...pa, 'layout': v}})),
          optNote('APPLY places the screen in LAYOUT too, below what is there (move it there later)'),
        ]),
      ]),
      optHead('ON THE PATCH GRID', top: 10),
      AppPanel(
        padding: const EdgeInsets.all(10),
        child: Row(children: [
          Expanded(
            child: Text(
                tiles.isEmpty
                    ? 'Not on the PATCH grid yet: APPLY puts it there.'
                    : 'Now on slot${tiles.length == 1 ? '' : 's'} ${tiles.join(', ')}. The tiles are marked MATRIX; they are selected, recorded and played like any fixture.',
                style: const TextStyle(color: AppColors.text, fontSize: 13)),
          ),
          AppButtonGroup(children: [
            AppButton('APPLY', width: 104, height: 40, onTap: () => _applyPatchAs(pa, mode, count, first, tiles)),
            AppButton('TAKE OFF', width: 104, height: 40, onTap: tiles.isEmpty ? null : () {
              for (final t in tiles) {
                c.del('fixtures/$t');
              }
            }),
          ]),
        ]),
      ),
    ]);
  }

  /// PATCH AS > APPLY: the tiles on the PATCH grid (and in LAYOUT, R110).
  void _applyPatchAs(Map<String, dynamic> pa, String mode, int count, int first, List<int> tiles) {
    for (final t in tiles) {
      c.del('fixtures/$t');
      c.del('layout/$t');
    }
    // R110: the screen in LAYOUT too, under everything placed so far
    var y = 0;
    for (final e in c.state.obj('layout').entries) {
      if (tiles.contains(int.tryParse(e.key))) continue;
      final l = e.value is Map ? e.value as Map : const {};
      y = math.max(y, ((l['y'] as num?) ?? 0).toInt() + ((l['h'] as num?) ?? 1).toInt() + 1);
    }
    var x = 0;
    final segs = (m['segments'] as List?) ?? const [];
    final pan = (m['panels'] as Map?) ?? const {};
    final mw = ((pan['w'] as num?) ?? 16).toInt() * ((pan['cols'] as num?) ?? 1).toInt();
    for (var i = 0; i < count; i++) {
      c.set('fixtures/${first + i}', {
        'label': mode == 'one'
            ? '${m['name'] ?? 'Matrix'}'
            : (i < segs.length && segs[i] is Map && '${(segs[i] as Map)['name'] ?? ''}'.isNotEmpty
                ? '${m['name'] ?? 'M'} ${(segs[i] as Map)['name']}'
                : '${m['name'] ?? 'M'} ${i + 1}'),
        'type': 'matrix',
        'matrix': widget.matrix,
        if (mode == 'segments') 'seg': i + 1,
      });
      if (pa['layout'] != false) {
        final sg = mode == 'segments' && i < segs.length && segs[i] is Map ? segs[i] as Map : null;
        final w = sg == null ? mw : ((sg['x1'] as num?) ?? mw).toInt() - ((sg['x0'] as num?) ?? 0).toInt();
        c.set('layout/${first + i}', {'x': x, 'y': y});
        x += math.max(1, w ~/ 4) + 1;
      }
    }
  }

  // --- small controls ------------------------------------------------------------------

  /// A number in an outlined field; a tap asks for the new one.
  Widget _val(String title, dynamic value, ValueChanged<int> onSet, {int max = 9999, double width = 70, String unit = ''}) =>
      OptValue('${value ?? 0}$unit',
          width: width,
          onTap: () => showDialog<void>(
                context: context,
                builder: (_) => NameDialog(
                  title: title,
                  initial: '${value ?? 0}',
                  onOk: (v) {
                    final n = int.tryParse(v.trim());
                    if (n != null) onSet(n.clamp(-1, max));
                  },
                ),
              ));

  /// A choice from a list, in the same outline (LED type, colour order).
  Widget _choice(List<String> options, String current, ValueChanged<String> onPick, double width) => PopupMenuButton<String>(
        onSelected: onPick,
        color: const Color(0xFF202020),
        itemBuilder: (_) => [
          for (final o in options) PopupMenuItem(value: o, child: Text(o, style: const TextStyle(color: AppColors.text))),
        ],
        child: Container(
          width: width,
          height: 36,
          padding: const EdgeInsets.symmetric(horizontal: 10),
          alignment: Alignment.centerLeft,
          decoration: BoxDecoration(
            color: const Color(0xFF1C1C1C),
            border: Border.all(color: dialogLine),
            borderRadius: BorderRadius.circular(6),
          ),
          child: Text('$current ▾', overflow: TextOverflow.ellipsis, style: const TextStyle(color: Color(0xFFE0E0E0), fontSize: 13)),
        ),
      );
}

extension on String {
  String get ifEmptyDash => isEmpty ? '-' : this;
}

/// The matrix drawn from its setup: the pixels (with the wiring numbers or
/// path), the segments as coloured rectangles.
class _MatrixPreview extends StatelessWidget {
  final Map<String, dynamic> matrix;
  final bool numbers, path, segmentsOnly, panels;
  final int? highlight;
  final Rect? drawing;
  const _MatrixPreview(
      {required this.matrix,
      this.numbers = false,
      this.path = false,
      this.segmentsOnly = false,
      this.panels = false,
      this.highlight,
      this.drawing});

  @override
  Widget build(BuildContext context) =>
      CustomPaint(size: Size.infinite, painter: _MatrixPainter(matrix, numbers, path, segmentsOnly, highlight, drawing, panels));
}

class _MatrixPainter extends CustomPainter {
  final Map<String, dynamic> m;
  final bool numbers, path, segmentsOnly, panels;
  final int? highlight;
  final Rect? drawing;
  _MatrixPainter(this.m, this.numbers, this.path, this.segmentsOnly, this.highlight, this.drawing, [this.panels = false]);

  static const _segColours = [Color(0xFF1E88E5), Color(0xFFE53935), Color(0xFF43A047), Color(0xFFFFB300), Color(0xFF8E24AA), Color(0xFF00ACC1)];

  @override
  void paint(Canvas canvas, Size size) {
    final (w, h) = matrixSize(m);
    if (w <= 0 || h <= 0) return;
    final cell = math.min(size.width / w, size.height / h);
    final dot = Paint()..color = const Color(0xFF2A3644);
    if (panels) {  // PANEL NUMBERS: each panel, its number in data order and its pixel range
      final p = (m['panels'] as Map?) ?? const {};
      final pw = ((p['w'] as num?) ?? 16).toInt(), ph = ((p['h'] as num?) ?? 16).toInt();
      for (var py = 0; py < h ~/ ph; py++) {
        for (var px = 0; px < w ~/ pw; px++) {
          final first = _panelIndex(m, px * pw, py * ph) ~/ (pw * ph);
          final r = Rect.fromLTWH(px * pw * cell + 1, py * ph * cell + 1, pw * cell - 2, ph * cell - 2);
          canvas.drawRRect(RRect.fromRectAndRadius(r, const Radius.circular(3)),
              Paint()..color = _segColours[first % _segColours.length].withValues(alpha: 0.35));
          canvas.drawRRect(
              RRect.fromRectAndRadius(r, const Radius.circular(3)),
              Paint()
                ..style = PaintingStyle.stroke
                ..color = Colors.white54);
          final tp = TextPainter(
              text: TextSpan(
                  text: 'P${first + 1}\n${first * pw * ph}-${(first + 1) * pw * ph - 1}',
                  style: TextStyle(color: Colors.white, fontSize: math.max(9, math.min(14, pw * cell / 6)))),
              textAlign: TextAlign.center,
              textDirection: TextDirection.ltr)
            ..layout(maxWidth: r.width);
          tp.paint(canvas, r.center - Offset(tp.width / 2, tp.height / 2));
        }
      }
      return;
    }
    for (var y = 0; y < h; y++) {
      for (var x = 0; x < w; x++) {
        canvas.drawRect(Rect.fromLTWH(x * cell + 0.5, y * cell + 0.5, cell - 1, cell - 1), dot);
      }
    }
    final segs = (m['segments'] as List?) ?? const [];
    for (var i = 0; i < segs.length; i++) {
      final s = segs[i] as Map;
      final r = Rect.fromLTRB(((s['x0'] as num?) ?? 0) * cell, ((s['y0'] as num?) ?? 0) * cell,
          ((s['x1'] as num?) ?? w) * cell, ((s['y1'] as num?) ?? h) * cell);
      final col = _segColours[i % _segColours.length];
      if (!segmentsOnly && !numbers) continue;
      canvas.drawRect(r, Paint()..color = col.withValues(alpha: s['on'] == false ? 0.08 : (numbers ? 0.12 : 0.35)));
      canvas.drawRect(
          r.deflate(1),
          Paint()
            ..style = PaintingStyle.stroke
            ..strokeWidth = highlight == i ? 3 : 1.5
            ..color = highlight == i ? Colors.white : col);
      if (!numbers && cell * 2 > 10) {
        final tp = TextPainter(
            text: TextSpan(text: '${i + 1}', style: const TextStyle(color: Colors.white, fontSize: 12)),
            textDirection: TextDirection.ltr)
          ..layout();
        tp.paint(canvas, r.topLeft + const Offset(4, 2));
      }
    }
    if (numbers || path) {
      final pts = List<Offset?>.filled(w * h, null);
      for (var y = 0; y < h; y++) {
        for (var x = 0; x < w; x++) {
          final n = wiringIndex(m, x, y);
          if (n >= 0 && n < pts.length) pts[n] = Offset((x + 0.5) * cell, (y + 0.5) * cell);
          if (numbers && cell >= 16) {
            final tp = TextPainter(
                text: TextSpan(
                    text: n < 0 ? '–' : '$n',  // a gap: no LED here (or one kept dark)
                    style: TextStyle(color: n < 0 ? Colors.white24 : Colors.white70, fontSize: math.min(10, cell * 0.4))),
                textDirection: TextDirection.ltr)
              ..layout();
            tp.paint(canvas, Offset((x + 0.5) * cell - tp.width / 2, (y + 0.5) * cell - tp.height / 2));
          }
        }
      }
      if (path) {
        final p = Path();
        var started = false;
        for (final o in pts) {
          if (o == null) continue;
          started ? p.lineTo(o.dx, o.dy) : p.moveTo(o.dx, o.dy);
          started = true;
        }
        canvas.drawPath(
            p,
            Paint()
              ..style = PaintingStyle.stroke
              ..strokeWidth = 1.2
              ..color = const Color(0xAAFFD740));
        if (pts.first != null) canvas.drawCircle(pts.first!, cell * 0.3, Paint()..color = const Color(0xFF44FF44));
      }
    }
    if (drawing != null) {
      canvas.drawRect(
          Rect.fromLTRB(drawing!.left * cell, drawing!.top * cell, drawing!.right * cell, drawing!.bottom * cell),
          Paint()
            ..style = PaintingStyle.stroke
            ..strokeWidth = 2
            ..color = Colors.white);
    }
  }

  @override
  bool shouldRepaint(_MatrixPainter old) => true;
}

/// A node's live frame (scaled down by the node, at most 1,024 pixels).
class _ViewPainter extends CustomPainter {
  final int w, h;
  final List<int> rgb;
  _ViewPainter(this.w, this.h, this.rgb);

  @override
  void paint(Canvas canvas, Size size) {
    if (w <= 0 || h <= 0) return;
    final cell = math.min(size.width / w, size.height / h);
    final p = Paint();
    for (var y = 0; y < h; y++) {
      for (var x = 0; x < w; x++) {
        final i = (y * w + x) * 3;
        p.color = Color.fromARGB(255, rgb[i], rgb[i + 1], rgb[i + 2]);
        canvas.drawRect(Rect.fromLTWH(x * cell, y * cell, cell - 0.5, cell - 0.5), p);
      }
    }
  }

  @override
  bool shouldRepaint(_ViewPainter old) => true;
}
