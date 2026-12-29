// The OPTIONS look (mockup 5.1-5.4), for every page with lists, functions or
// settings: a list of plain rows (the selected one grey), the page's
// functions as one black-rimmed column of big buttons on the right, and
// settings as a label with outlined segments, fields and checkboxes (the
// dialogs' look, dialogs.dart).

import 'package:flutter/material.dart';

import 'app_button.dart';
import 'app_theme.dart';
import 'dialogs.dart';

const _rowLine = Color(0xFF2A3440);
const _rowSel = Color(0xFF9A9A9A);
const _listLine = Color(0xFF0E141B);

/// A section title (SHOW FILES ON THE BOX, NODES, UNIVERSES ...).
Widget optHead(String text, {double top = 0}) => Padding(
      padding: EdgeInsets.fromLTRB(12, top + 6, 8, 8),
      child: Text(text, style: appHeader),
    );

/// A grey note under a panel or a setting.
Widget optNote(String text) => Text(text, style: const TextStyle(color: AppColors.header, fontSize: 12));

/// One cell of an [OptRow]: text (or a widget) and its share of the width
/// (the mockup's name 4, middle 3, small 2).
class OptCell {
  final String text;
  final Widget? child;
  final int flex;
  const OptCell(this.text, [this.flex = 3]) : child = null;
  const OptCell.widget(Widget this.child, [this.flex = 2]) : text = '';
}

/// A list in a navy panel; [rows] are [OptRow]s. [scroll]: the rows scroll
/// (the panel fills the height it gets).
class OptList extends StatelessWidget {
  final List<Widget> rows;
  final bool scroll;
  final Widget? empty;
  const OptList({super.key, required this.rows, this.scroll = false, this.empty});

  @override
  Widget build(BuildContext context) => Container(
        decoration: BoxDecoration(
          color: AppColors.panel,
          border: Border.all(color: _listLine),
          borderRadius: BorderRadius.circular(6),
        ),
        clipBehavior: Clip.antiAlias,
        child: rows.isEmpty && empty != null
            ? Padding(padding: const EdgeInsets.all(12), child: empty)
            : scroll
                ? ListView(padding: EdgeInsets.zero, children: rows)
                : Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: rows),
      );
}

/// A row of an [OptList]: 44 high with a line under it; selected: grey with
/// dark text; [header]: the column names, small and grey.
class OptRow extends StatelessWidget {
  final List<OptCell> cells;
  final bool selected, header;
  final Widget? leading;
  final VoidCallback? onTap, onDoubleTap;
  const OptRow(this.cells,
      {super.key, this.selected = false, this.header = false, this.leading, this.onTap, this.onDoubleTap});

  @override
  Widget build(BuildContext context) {
    final colour = header ? AppColors.header : (selected ? const Color(0xFF1A1A1A) : AppColors.text);
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: onTap,
      onDoubleTap: onDoubleTap,
      child: Container(
        constraints: BoxConstraints(minHeight: header ? 30 : 44),
        padding: const EdgeInsets.symmetric(horizontal: 10),
        decoration: BoxDecoration(
          color: selected && !header ? _rowSel : null,
          border: const Border(bottom: BorderSide(color: _rowLine)),
        ),
        child: Row(children: [
          if (leading != null) ...[leading!, const SizedBox(width: 10)],
          for (var i = 0; i < cells.length; i++) ...[
            if (i > 0) const SizedBox(width: 10),
            Expanded(
              flex: cells[i].flex,
              child: cells[i].child ??
                  Text(cells[i].text,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(color: colour, fontSize: header ? 12 : 14)),
            ),
          ],
        ]),
      ),
    );
  }
}

/// A status dot in a list row: green on, red off, orange new / warning.
Widget optDot(Color colour) => Container(
      width: 9,
      height: 9,
      decoration: BoxDecoration(color: colour, shape: BoxShape.circle),
    );

const optDotOn = Color(0xFF44FF44), optDotOff = Color(0xFFFF3B3B), optDotWarn = Color(0xFFFFA726);

/// The page's functions (NEW, OPEN, SAVE ...): a button of the column.
Widget fnButton(String label, VoidCallback? onTap, {bool lit = false}) =>
    AppButton(label, width: 80, height: 44, lit: lit, onTap: onTap);

/// The page's functions on the right: black-rimmed groups of [fnButton]s, one
/// under the other, from [top] (level with the list under its title), and a
/// small [hint] under them.
class FunctionColumn extends StatelessWidget {
  final List<List<Widget>> groups;
  final String? hint;
  final double top;
  final List<double> gaps; // above group 1, 2 ... (default 10)
  const FunctionColumn({super.key, required this.groups, this.hint, this.top = 38, this.gaps = const []});

  @override
  Widget build(BuildContext context) => SizedBox(
        width: 84,
        child: SingleChildScrollView(
          child: Column(children: [
            SizedBox(height: top),
            for (var i = 0; i < groups.length; i++) ...[
              if (i > 0) SizedBox(height: i - 1 < gaps.length ? gaps[i - 1] : 10),
              AppButtonGroup(axis: Axis.vertical, children: groups[i]),
            ],
            if (hint != null)
              Padding(
                padding: const EdgeInsets.all(6),
                child: Text(hint!, style: const TextStyle(color: Color(0x61FFFFFF), fontSize: 10)),
              ),
          ]),
        ),
      );
}

/// A setting: the label right-aligned, then its controls (segments, fields,
/// checkboxes, a note).
Widget optSetting(String label, List<Widget> controls, {double labelWidth = 110}) => Padding(
      padding: const EdgeInsets.symmetric(vertical: 5),
      child: Row(children: [
        SizedBox(
          width: labelWidth,
          child: Text(label,
              textAlign: TextAlign.right, style: const TextStyle(color: Color(0xFFD0D0D0), fontSize: 14)),
        ),
        const SizedBox(width: 12),
        Expanded(
          child: Wrap(spacing: 12, runSpacing: 6, crossAxisAlignment: WrapCrossAlignment.center, children: controls),
        ),
      ]),
    );

/// Outlined segments (ON | OFF, 30 | 40 | 44): the chosen one grey.
class OptSegments extends StatelessWidget {
  final List<(String, String)> options; // (id, label)
  final String current;
  final ValueChanged<String>? onPick;
  final double minWidth;

  /// Options shown greyed out and not pickable (not there yet, e.g. LINE-IN).
  final Set<String> disabled;
  const OptSegments(
      {super.key, required this.options, required this.current, this.onPick, this.minWidth = 70, this.disabled = const {}});

  @override
  Widget build(BuildContext context) => Opacity(
        opacity: onPick == null ? 0.45 : 1,
        child: Container(
          height: 40,
          decoration: BoxDecoration(border: Border.all(color: dialogLine), borderRadius: BorderRadius.circular(6)),
          clipBehavior: Clip.antiAlias,
          child: Row(mainAxisSize: MainAxisSize.min, children: [
            for (var i = 0; i < options.length; i++)
              GestureDetector(
                onTap: onPick == null || disabled.contains(options[i].$1) ? null : () => onPick!(options[i].$1),
                child: Container(
                  constraints: BoxConstraints(minWidth: minWidth),
                  padding: const EdgeInsets.symmetric(horizontal: 8),
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    color: options[i].$1 == current ? dialogStripGrey : Colors.transparent,
                    border: i == 0 ? null : const Border(left: BorderSide(color: dialogLine)),
                  ),
                  child: Text(options[i].$2,
                      style: TextStyle(
                          color: disabled.contains(options[i].$1)
                              ? const Color(0xFF5A5A5A)
                              : options[i].$1 == current
                                  ? const Color(0xFF1A1A1A)
                                  : const Color(0xFFE0E0E0),
                          fontSize: 13)),
                ),
              ),
          ]),
        ),
      );
}

/// A value in an outlined field; a tap edits it ([onTap] asks for the new one).
class OptValue extends StatelessWidget {
  final String value;
  final double width;
  final VoidCallback? onTap;
  const OptValue(this.value, {super.key, this.width = 90, this.onTap});

  @override
  Widget build(BuildContext context) => GestureDetector(
        onTap: onTap,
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
          child: Text(value,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(color: onTap == null ? const Color(0x80E0E0E0) : const Color(0xFFE0E0E0), fontSize: 14)),
        ),
      );
}

/// A checkbox in the same outline.
Widget optCheck(bool value, ValueChanged<bool>? onChanged) => Opacity(
      opacity: onChanged == null ? 0.45 : 1,
      child: DialogCheckbox(value: value, onChanged: onChanged ?? (_) {}),
    );

/// The settings panel: navy, rows of [optSetting].
Widget optSettings(List<Widget> rows) => AppPanel(
      padding: const EdgeInsets.all(12),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: rows),
    );
