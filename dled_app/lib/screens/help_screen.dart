// HELP, from the ? on PLAYBACK: type a question, or look through the topics
// per page. A tap opens a topic in the list. The search is help_search.dart,
// the texts are help_text.dart; both are in the app, so it also works
// without a box.

import 'package:dled_ui/app_button.dart';
import 'package:dled_ui/app_theme.dart';
import 'package:dled_ui/dialogs.dart';
import 'package:flutter/material.dart';

import '../help/help_search.dart';
import '../help/help_text.dart';
import '../proto/box_client.dart';
import '../proto/end_user_mode.dart';

class HelpScreen extends StatefulWidget {
  final BoxClient client;
  const HelpScreen({super.key, required this.client});

  @override
  State<HelpScreen> createState() => _HelpScreenState();
}

class _HelpScreenState extends State<HelpScreen> {
  final _query = TextEditingController();
  final _scroll = ScrollController();
  List<HelpTopic>? _found; // null: nothing typed, the pages
  // END USER: only what end users can do
  final _topics = endUserMode.value ? userTopics : helpTopics;
  final _index = endUserMode.value ? userIndex : helpIndex;
  late String _page = _topics.first.page; // the page that is open in the list
  HelpTopic? _topic; // the topic that is open

  @override
  void dispose() {
    _query.dispose();
    _scroll.dispose();
    super.dispose();
  }

  void _search(String q) {
    setState(() {
      _found = q.trim().isEmpty ? null : _index.find(q);
      _topic = _found?.firstOrNull; // the best answer is open at once
    });
    if (_scroll.hasClients) _scroll.jumpTo(0);
  }

  void _tapTopic(HelpTopic t) => setState(() => _topic = _topic == t ? null : t);

  Widget _pageRow(String page, bool open) => GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: () => setState(() {
          _page = open ? '' : page;
          _topic = null;
        }),
        child: Container(
          height: 40,
          padding: const EdgeInsets.symmetric(horizontal: 10),
          color: const Color(0xFF223044),
          child: Row(children: [
            Expanded(
              child: Text(page,
                  style: const TextStyle(color: AppColors.text, fontSize: 14, fontWeight: FontWeight.bold)),
            ),
            Icon(open ? Icons.expand_less : Icons.expand_more, color: AppColors.header, size: 20),
          ]),
        ),
      );

  // [showPage]: a search result says which page it is about
  Widget _topicRow(HelpTopic t, {bool showPage = false}) {
    final open = _topic == t;
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: () => _tapTopic(t),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
        decoration: BoxDecoration(
          color: open ? const Color(0xFF1C2733) : null,
          border: const Border(bottom: BorderSide(color: Color(0xFF2A3440))),
        ),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Row(children: [
            Expanded(
              child: Text(t.title,
                  style: TextStyle(
                      color: open ? Colors.white : AppColors.text,
                      fontSize: 16,
                      fontWeight: open ? FontWeight.bold : FontWeight.normal)),
            ),
            if (showPage) Text(t.page, style: const TextStyle(color: AppColors.header, fontSize: 12)),
          ]),
          if (open)
            Padding(padding: const EdgeInsets.only(top: 8), child: Text.rich(_spans(t.text))),
        ]),
      ),
    );
  }

  // [NAME] in a text: the button's name, bold and white
  static TextSpan _spans(String text) {
    final out = <TextSpan>[];
    text.splitMapJoin(RegExp(r'\[([^\]]+)\]'), onMatch: (m) {
      out.add(TextSpan(text: m[1], style: const TextStyle(color: Colors.white, fontWeight: FontWeight.bold)));
      return '';
    }, onNonMatch: (s) {
      out.add(TextSpan(text: s));
      return '';
    });
    return TextSpan(style: const TextStyle(color: AppColors.text, fontSize: 15, height: 1.45), children: out);
  }

  @override
  Widget build(BuildContext context) {
    final found = _found;
    final pages = {for (final t in _topics) t.page};
    return Scaffold(
      backgroundColor: AppColors.background,
      body: SafeArea(
        child: Column(children: [
          ListenableBuilder(
            listenable: widget.client,
            builder: (context, _) => AppTopBar(
              connected: widget.client.connected,
              left: const [],
              right: [AppButton('‹', onTap: () => Navigator.of(context).pop())],
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(8, 2, 8, 8),
            child: Container(
              height: 48,
              padding: const EdgeInsets.only(left: 12),
              decoration: BoxDecoration(
                color: const Color(0xFF1C1C1C),
                border: Border.all(color: dialogLine),
                borderRadius: BorderRadius.circular(6),
              ),
              child: Row(children: [
                const Icon(Icons.search, color: AppColors.header, size: 22),
                const SizedBox(width: 10),
                Expanded(
                  child: TextField(
                    controller: _query,
                    onChanged: _search,
                    style: const TextStyle(color: Color(0xFFE0E0E0), fontSize: 17),
                    cursorColor: const Color(0xFFE0E0E0),
                    decoration: const InputDecoration(
                      isDense: true,
                      border: InputBorder.none,
                      contentPadding: EdgeInsets.zero,
                      hintText: 'What do you want to do?',
                      hintStyle: TextStyle(color: AppColors.header, fontSize: 17),
                    ),
                  ),
                ),
                if (_query.text.isNotEmpty)
                  GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onTap: () {
                      _query.clear();
                      _search('');
                    },
                    child: const SizedBox(
                        width: 48, height: 48, child: Icon(Icons.close, color: AppColors.header, size: 20)),
                  ),
              ]),
            ),
          ),
          Expanded(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(8, 0, 8, 8),
              child: Container(
                decoration: BoxDecoration(
                  color: AppColors.panel,
                  border: Border.all(color: AppColors.panelLine),
                  borderRadius: BorderRadius.circular(6),
                ),
                clipBehavior: Clip.antiAlias,
                child: ListView(controller: _scroll, padding: EdgeInsets.zero, children: [
                  if (found == null)
                    for (final p in pages) ...[
                      _pageRow(p, p == _page),
                      if (p == _page)
                        for (final t in _topics)
                          if (t.page == p) _topicRow(t),
                    ]
                  else if (found.isEmpty)
                    const Padding(
                      padding: EdgeInsets.all(14),
                      child: Text('Nothing found. Try one or two other words, or empty the field to see every topic.',
                          style: TextStyle(color: AppColors.text, fontSize: 15)),
                    )
                  else
                    for (final t in found) _topicRow(t, showPage: true),
                ]),
              ),
            ),
          ),
        ]),
      ),
    );
  }
}
