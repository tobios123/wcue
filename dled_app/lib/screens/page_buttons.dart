// The PAGE buttons of PLAYBACK, PATCH, EDIT and GROUPS: 1 2 3 ... and +.
// A page has a button when something is on it or when it was opened in this
// run of the app (with +), so an empty page made with + stays until the app
// restarts; + makes pages up to [maxPages]. There is no "-": a page with
// nothing on it goes by itself at the next start.

import 'dart:math';

import 'package:dled_ui/app_button.dart';
import 'package:flutter/widgets.dart';

/// The most pages + makes (a show with more, e.g. an import, shows them all).
const maxPages = 10;

// per kind ('playbacks', 'fixtures', 'groups'): how many pages were opened
final _opened = <String, int>{};

/// How many page buttons [kind] has: the pages with something on them
/// ([used]), the pages opened, and [page] (the one shown).
int shownPages(String kind, int used, int page) {
  final n = max(max(used, page + 1), _opened[kind] ?? 0).clamp(1, 99);
  _opened[kind] = max(_opened[kind] ?? 0, page + 1);
  return n;
}

/// For the tests: forget the opened pages.
@visibleForTesting
void forgetOpenedPages() => _opened.clear();

/// How many pages hold [numbers] (1-based playback / fixture / group numbers,
/// 64 to a page).
int usedPages(Iterable<String> numbers) {
  var last = 0;
  for (final k in numbers) {
    final n = int.tryParse(k) ?? 0;
    if (n > last) last = n;
  }
  return (last + 63) ~/ 64;
}

/// 1 2 3 ... (the one shown lit) and, with [plus], + for the next page.
class PageButtons extends StatelessWidget {
  final int pages, page;
  final ValueChanged<int> onPage;
  final bool plus;
  final double width, height;
  const PageButtons(
      {super.key,
      required this.pages,
      required this.page,
      required this.onPage,
      this.plus = true,
      this.width = 34,
      this.height = appButtonHeight});

  @override
  Widget build(BuildContext context) => AppButtonGroup(children: [
        for (var p = 0; p < pages; p++)
          AppButton('${p + 1}', width: width, height: height, lit: p == page, onTap: () => onPage(p)),
        if (plus)
          AppButton('+', width: width, height: height, onTap: pages < maxPages ? () => onPage(pages) : null),
      ]);
}
