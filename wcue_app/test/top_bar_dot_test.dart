// The top bar's connection dot: its colour per link, and a tap (every page)
// opens the connection page. A tap on the logo: the app's full screen.

import 'package:wcue_ui/app_button.dart';
import 'package:wcue_ui/wcue_logo.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

Color dotColour(WidgetTester t) {
  final boxes = t.widgetList<Container>(find.descendant(of: find.byType(AppTopBar), matching: find.byType(Container)));
  for (final b in boxes) {
    final d = b.decoration;
    if (d is BoxDecoration && d.shape == BoxShape.circle) return d.color!.withValues(alpha: 1);
  }
  throw StateError('no dot');
}

Finder dot() => find.byWidgetPredicate(
    (w) => w is Container && w.decoration is BoxDecoration && (w.decoration as BoxDecoration).shape == BoxShape.circle);

Widget bar({required bool connected, VoidCallback? onDot}) => MaterialApp(
      home: Scaffold(body: AppTopBar(left: const [AppButton('PATCH')], connected: connected, onDot: onDot)),
    );

void main() {
  tearDown(() {
    topBarLink.value = TopBarLink.box;
    topBarDotTap = null;
    topBarLogoTap = null;
  });

  testWidgets('a tap on the logo is not a tap on the dot, and moves nothing', (t) async {
    var dots = 0, logos = 0;
    topBarDotTap = () => dots++;
    await t.pumpWidget(bar(connected: true));
    final at = t.getRect(find.byType(WcueLogo));
    topBarLogoTap = () => logos++;
    await t.pumpWidget(bar(connected: true, onDot: () => dots++));
    expect(t.getRect(find.byType(WcueLogo)), at);
    await t.tap(find.byType(WcueLogo));
    await t.pump(const Duration(milliseconds: 400));
    expect((dots, logos), (0, 1));
  });

  testWidgets('green on a box, blue on THIS DEVICE, red without', (t) async {
    await t.pumpWidget(bar(connected: true));
    expect(dotColour(t), const Color(0xFF44FF44));
    topBarLink.value = TopBarLink.device;
    await t.pumpWidget(bar(connected: true));
    expect(dotColour(t), const Color(0xFF448AFF));
    topBarLink.value = TopBarLink.connecting;
    await t.pumpWidget(bar(connected: false));
    await t.pump(const Duration(milliseconds: 300)); // pulsing
    expect(dotColour(t), const Color(0xFFFF3B3B));
  });

  testWidgets('a tap on the dot: the page\'s own action, else the app\'s', (t) async {
    var app = 0, page = 0;
    topBarDotTap = () => app++;
    await t.pumpWidget(bar(connected: true));
    await t.tap(dot());
    await t.pump(const Duration(milliseconds: 400));
    expect(app, 1);
    await t.pumpWidget(bar(connected: true, onDot: () => page++));
    await t.tap(dot());
    await t.pump(const Duration(milliseconds: 400));
    expect((app, page), (1, 1));
  });
}
