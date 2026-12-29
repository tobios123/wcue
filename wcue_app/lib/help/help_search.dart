// The search of the HELP page: finds topics by the words people use, not only
// the words on the buttons. In the app itself: no internet, no box needed.
//
// A word matches a topic's title, its keywords or its text; the title and the
// keywords count most, and a rare word more than one that is everywhere. Word
// order doesn't matter. Plurals, words of the same meaning ([_same], English
// and Dutch) and small typing errors match too, for a little less.

import 'dart:math';

/// One thing HELP explains.
class HelpTopic {
  /// The page it is on (its heading in the list).
  final String page;
  final String title;

  /// Plain text; [NAME] is a button or setting as it is on the screen.
  final String text;

  /// More words people may type for it, separated by spaces; not shown.
  final String words;

  /// What it says in END USER mode, '' for the same as [text]; null: not
  /// there, it is about something end users can't do.
  final String? user;
  const HelpTopic(this.page, this.title, this.text, [this.words = '', this.user]);
}

// words that say nothing about what is looked for (after [_plain])
const _skip = {
  'a', 'an', 'the', 'is', 'are', 'am', 'be', 'do', 'does', 'did', 'i', 'my', 'me', 'you', 'your', 'we', 'it', 'its', //
  'this', 'that', 'there', 'to', 'of', 'in', 'on', 'at', 'for', 'with', 'and', 'or', 'as', 'by', 'from', 'how', 'what',
  'where', 'when', 'why', 'which', 'who', 'can', 'could', 'should', 'would', 'will', 'want', 'need', 'get', 'have',
  'has', 'if', 'so', 'just', 'some', 'please', 'mean', 'make',
  'de', 'het', 'een', 'ben', 'zijn', 'ik', 'mijn', 'je', 'jij', 'wij', 'dit', 'dat', 'deze', 'die', 'er', 'te',
  'van', 'op', 'voor', 'met', 'en', 'als', 'naar', 'hoe', 'wat', 'waar', 'waarom', 'wanneer', 'welke', 'wie',
  'kan', 'kun', 'kunnen', 'moet', 'moeten', 'wil', 'willen', 'heb', 'heeft', 'doe', 'doet', 'doen', 'ook', 'om', 'dan',
};

// words that mean about the same here
const _same = [
  'light lights lamp lamps licht lichten lampen spot spots fixture fixtures armatuur',
  'brightness bright brighter dim dimmer dimmen darker intensity level helderheid helder feller donkerder sterkte',
  'dark darkness donker black blackout zwart',
  'off stop uit stoppen uitzetten uitdoen release loslaten',
  'start play run aan aanzetten starten afspelen go',
  'fast faster slow slower speed tempo snel sneller snelheid langzaam langzamer traag',
  'colour color colours kleur kleuren rgb',
  'button buttons knop knoppen key tile tiles tegel tegels toets',
  'page pages pagina paginas bladzijde tab',
  'name rename naam hernoemen noemen label',
  'move moving movement position pan tilt beweging bewegen positie draaien stand',
  'music sound audio mic microphone muziek geluid microfoon beat bass',
  'save saved opslaan bewaren store',
  'open load laden openen',
  'delete remove erase clear verwijderen wissen weghalen weg',
  'copy backup kopie reservekopie',
  'network wifi internet connection connect connected netwerk verbinding verbinden verbonden',
  'password pin code wachtwoord pincode',
  'change edit adjust set wijzigen aanpassen veranderen instellen bewerken',
  'broken problem error wrong kapot probleem fout werkt stuk',
  'slider fader schuif schuifregelaar',
  'fade fading overgang overvloeien',
  'group groups groep groepen',
  'swap exchange wisselen verwisselen omwisselen ruilen',
  'screen display matrix scherm ledscherm',
  'update version firmware versie nieuwe bijwerken',
  'help hulp uitleg manual handleiding',
];

const _accents = {'á': 'a', 'à': 'a', 'ä': 'a', 'é': 'e', 'è': 'e', 'ë': 'e', 'ê': 'e', 'í': 'i', 'ï': 'i', //
  'ó': 'o', 'ö': 'o', 'ú': 'u', 'ü': 'u', 'ç': 'c', 'ñ': 'n'};

/// The words of [s], in small letters.
List<String> _split(String s) {
  final plain = s.toLowerCase().split('').map((c) => _accents[c] ?? c).join();
  return [for (final m in RegExp('[a-z0-9]+').allMatches(plain)) m[0]!];
}

/// [w] without its plural: the same for one and more (lamp, lamps, lampen).
String _plain(String w) {
  var s = w;
  if (s.length > 5 && s.endsWith('en')) {
    s = s.substring(0, s.length - 2);
    if (s[s.length - 1] == s[s.length - 2]) s = s.substring(0, s.length - 1); // knoppen: knop
  } else if (s.length > 3 && s.endsWith('s') && !s.endsWith('ss')) {
    s = s.substring(0, s.length - 1);
  }
  return s;
}

/// Whether [a] and [b] differ by at most [most] typing errors (a letter
/// missing, extra, wrong, or two swapped).
bool _near(String a, String b, int most) {
  if ((a.length - b.length).abs() > most) return false;
  var before = <int>[], last = [for (var j = 0; j <= b.length; j++) j];
  for (var i = 1; i <= a.length; i++) {
    final row = [i];
    for (var j = 1; j <= b.length; j++) {
      var d = min(min(last[j], row[j - 1]) + 1, last[j - 1] + (a[i - 1] == b[j - 1] ? 0 : 1));
      if (i > 1 && j > 1 && a[i - 1] == b[j - 2] && a[i - 2] == b[j - 1]) d = min(d, before[j - 2] + 1);
      row.add(d);
    }
    before = last;
    last = row;
  }
  return last[b.length] <= most;
}

// How well word [w] of a topic fits the typed word [q]: 0 not .. 1 the same.
double _fit(String q, String w) {
  if (q == w) return 1;
  if (q.length >= 3 && w.startsWith(q)) return 0.8; // still typing
  if (w.length >= 4 && q.startsWith(w)) return 0.6; // a longer word made with it
  if (q.length >= 4 && q[0] == w[0] && _near(q, w, q.length >= 8 ? 2 : 1)) return 0.5;
  return 0;
}

class HelpIndex {
  final List<HelpTopic> topics;
  // per topic: its words with their weight (title 5, page and keywords 4, text 1)
  late final List<Map<String, double>> _words = [
    for (final t in topics)
      () {
        final m = <String, double>{};
        void add(String s, double weight) {
          for (final w in _split(s)) {
            final p = _plain(w);
            m[p] = max(m[p] ?? 0, weight);
          }
        }

        add(t.text, 1);
        add(t.page, 2);
        add(t.words, 4);
        add(t.title, 5);
        return m;
      }()
  ];
  late final List<Set<String>> _groups = [for (final g in _same) {for (final w in g.split(' ')) _plain(w)}];
  HelpIndex(this.topics);

  /// The topics that answer [query], the best first; none for an empty one.
  List<HelpTopic> find(String query) {
    final all = _split(query);
    var asked = {for (final w in all) if (!_skip.contains(w)) _plain(w)};
    if (asked.isEmpty) asked = {for (final w in all) _plain(w)};
    if (asked.isEmpty) return const [];
    final score = List<double>.filled(topics.length, 0);
    for (final q in asked) {
      final fits = _scores(q);
      final hit = fits.where((f) => f > 0).length;
      if (hit == 0) continue;
      final rare = log(1 + topics.length / hit);
      for (var i = 0; i < topics.length; i++) {
        score[i] += fits[i] * rare;
      }
    }
    final best = score.reduce(max);
    if (best <= 0) return const [];
    final found = [for (var i = 0; i < topics.length; i++) if (score[i] >= best * 0.35) i]
      ..sort((a, b) => score[b] != score[a] ? score[b].compareTo(score[a]) : a - b);
    return [for (final i in found.take(12)) topics[i]];
  }

  // Every topic's score for one typed word: the word itself, else words that
  // mean the same (also when it is typed with an error).
  List<double> _scores(String q) {
    // a typing error counts only when no topic and no group knows the word itself
    final known = _groups.any((g) => g.contains(q)) || _words.any((m) => m.containsKey(q));
    final also = <String>{
      for (final g in _groups)
        if (known ? g.contains(q) : q.length >= 4 && g.any((w) => _fit(q, w) >= 0.5)) ...g
    };
    return [
      for (final m in _words)
        () {
          var s = 0.0;
          m.forEach((w, weight) {
            var f = _fit(q, w);
            if (known && f <= 0.5) f = 0;
            if (f < 0.7 && also.contains(w)) f = 0.7;
            s = max(s, f * weight);
          });
          return s;
        }()
    ];
  }
}
