// GROUPS (DLED2_UX_FLOW.md 3, from PATCH): stored selections, as POSITIONS
// stores positions. Top: 8 x 8 groups (pages of 64); bottom: the fixtures,
// where the working selection is made. Tap a group to load its fixtures into
// the working selection; STORE + a group keeps the working selection there
// (in the order the fixtures were tapped: that order is the palette spread
// and the EFFECTS' pixel order); RENAME, SWAP, DELETE as POSITIONS.

import 'package:dled_ui/app_button.dart';
import 'package:dled_ui/app_theme.dart';
import 'package:dled_ui/dialogs.dart';
import 'package:dled_ui/fixture_grid.dart';
import 'package:flutter/material.dart';

import '../proto/box_client.dart';
import '../proto/show_view.dart';
import 'page_buttons.dart';

class GroupsScreen extends StatefulWidget {
  final BoxClient client;
  final List<int> initial; // fixtures selected on PATCH (1-based)
  const GroupsScreen({super.key, required this.client, this.initial = const []});

  @override
  State<GroupsScreen> createState() => _GroupsScreenState();
}

class _GroupsScreenState extends State<GroupsScreen> {
  String? _mode; // store / rename / swap / delete
  int? _swapFrom, _chosen;
  int _gPage = 0, _fPage = 0;
  late final List<int> _work = List.of(widget.initial);

  BoxClient get c => widget.client;

  void _tapGroup(int g) {
    final has = c.state.get('groups/$g') != null;
    switch (_mode) {
      case 'store':
        c.set('groups/$g', {'name': '${c.state.get('groups/$g/name') ?? 'Group $g'}', 'fixtures': List.of(_work)});
        _chosen = g;
      case 'rename':
        if (has) {
          showDialog<void>(
            context: context,
            builder: (_) => NameDialog(
              title: 'RENAME GROUP',
              initial: '${c.state.get('groups/$g/name') ?? ''}',
              onOk: (v) => c.set('groups/$g', {'name': v}),
            ),
          );
        }
      case 'swap':
        if (_swapFrom == null) {
          if (has) setState(() => _swapFrom = g);
          return;
        }
        if (_swapFrom != g) {
          final a = c.state.obj('groups/$_swapFrom'), b = c.state.obj('groups/$g');
          if (b.isEmpty) {
            c.del('groups/$_swapFrom');
          } else {
            c.set('groups/$_swapFrom', {'name': b['name'], 'fixtures': b['fixtures']});
          }
          c.set('groups/$g', {'name': a['name'], 'fixtures': a['fixtures']});
        }
        _swapFrom = null;
      case 'delete':
        if (has) c.del('groups/$g');
        if (_chosen == g) _chosen = null;
      default:
        if (has) {
          _chosen = g;
          _work
            ..clear()
            ..addAll([for (final f in c.state.list('groups/$g/fixtures')) (f as num).toInt()]);
        }
    }
    setState(() => _mode = null);
  }

  void _toggleFixture(int tile) {
    final s = _fPage * 64 + tile + 1;
    setState(() => _work.contains(s) ? _work.remove(s) : _work.add(s));
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: c,
        builder: (context, _) {
          AppButton arm(String l, String m) => AppButton(l,
              lit: _mode == m,
              onTap: () => setState(() {
                    _mode = _mode == m ? null : m;
                    _swapFrom = null;
                  }));
          final groups = <GridFixture>[];
          var lastGroup = 0;
          c.state.obj('groups').forEach((k, v) {
            final n = int.tryParse(k);
            if (n == null || v is! Map) return;
            if (n > lastGroup) lastGroup = n;
            if ((n - 1) ~/ 64 != _gPage) return;
            groups.add(_GroupTile((n - 1) % 64, '${v['name'] ?? ''}', ((v['fixtures'] as List?) ?? const []).length));
          });
          final gPages = shownPages('groups', (lastGroup + 63) ~/ 64, _gPage);
          final chosenTile = _chosen != null && (_chosen! - 1) ~/ 64 == _gPage ? {(_chosen! - 1) % 64} : <int>{};
          return Scaffold(
            backgroundColor: AppColors.background,
            body: SafeArea(
              child: Column(children: [
                AppTopBar(
                  connected: c.connected,
                  left: const [],
                  right: [
                    arm('STORE', 'store'),
                    arm('RENAME', 'rename'),
                    arm('SWAP', 'swap'),
                    arm('DELETE', 'delete'),
                    AppButton('‹', width: 44, onTap: () => Navigator.of(context).pop()),
                  ],
                ),
                _bar('GROUPS', gPages, _gPage, (p) => setState(() => _gPage = p),
                    _mode == 'store' ? 'tap a group to store the ${_work.length} fixtures below' : ''),
                Expanded(
                  flex: 5,
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 8),
                    child: AppPanel(
                      padding: const EdgeInsets.all(4),
                      child: FixtureGrid(
                        fixtures: groups,
                        selected: chosenTile,
                        recorded: _swapFrom != null && (_swapFrom! - 1) ~/ 64 == _gPage ? {(_swapFrom! - 1) % 64} : const {},
                        square: false,
                        titleSize: 11,
                        onToggle: (t) => _tapGroup(_gPage * 64 + t + 1),
                        onSet: (_, _) {},
                      ),
                    ),
                  ),
                ),
                _bar(
                    _chosen != null
                        ? 'FIXTURES - ${c.state.get('groups/$_chosen/name') ?? ''} (tap to change, STORE to keep)'
                        : 'FIXTURES - the working selection',
                    shownPages('fixtures', c.state.fixturePages, _fPage),
                    _fPage,
                    (p) => setState(() => _fPage = p),
                    '${_work.length} selected'),
                Expanded(
                  flex: 5,
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(8, 0, 8, 8),
                    child: AppPanel(
                      padding: const EdgeInsets.all(4),
                      child: FixtureGrid(
                        fixtures: c.state.fixturesOnPage(_fPage),
                        selected: {for (final s in _work) if ((s - 1) ~/ 64 == _fPage) (s - 1) % 64},
                        recorded: const {},
                        square: false,
                        titleSize: 11,
                        onToggle: _toggleFixture,
                        onSet: (t, on) {
                          final s = _fPage * 64 + t + 1;
                          if (on != _work.contains(s)) _toggleFixture(t);
                        },
                      ),
                    ),
                  ),
                ),
              ]),
            ),
          );
        },
      );

  Widget _bar(String title, int pages, int page, ValueChanged<int> onPage, String note) => Padding(
        padding: const EdgeInsets.fromLTRB(12, 2, 8, 4),
        child: SizedBox(
          height: 30,
          child: Row(children: [
            Flexible(child: Text(title, overflow: TextOverflow.ellipsis, style: appHeader)),
            const SizedBox(width: 10),
            Text(note, style: const TextStyle(color: Color(0x80FFFFFF), fontSize: 10)),
            const Spacer(),
            PageButtons(pages: pages, page: page, onPage: onPage, width: 30, height: 26),
          ]),
        ),
      );
}

class _GroupTile implements GridFixture {
  @override
  final int slot;
  @override
  final String label;
  final int count;
  _GroupTile(this.slot, this.label, this.count);
  @override
  bool get isPatched => true;
  @override
  String get manufacturer => '$count fixture${count == 1 ? '' : 's'}';
  @override
  String get model => '';
  @override
  String get mode => '';
  @override
  int get address => 0;
  @override
  bool get invertPan => false;
  @override
  bool get invertTilt => false;
  @override
  bool get swapPanTilt => false;
  @override
  bool get virtualDimmer => false;
}
