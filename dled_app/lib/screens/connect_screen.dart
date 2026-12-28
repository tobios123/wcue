// CONNECT (DLED2_UX_FLOW.md 2.1, mockup 1.1): the box's address, CONNECT.
// Skipped when the page is served by the box itself (main.dart connects to
// the page's own host). On Windows and Android it lists the boxes it finds
// (UDP broadcast and mDNS, R2c); tap one, or type an address. Android 17
// and later: PICK shows the system's own list (R2d, no local network
// permission needed for the box picked there); CONNECT and FIND ask for the
// local network permission first (looking at the start only when allowed).

import 'package:dled_ui/app_button.dart';
import 'package:dled_ui/app_theme.dart';
import 'package:flutter/material.dart';

import '../proto/box_client.dart';
import '../proto/box_picker.dart';
import '../proto/discovery.dart';

class ConnectScreen extends StatefulWidget {
  final BoxClient client;
  const ConnectScreen({super.key, required this.client});

  @override
  State<ConnectScreen> createState() => _ConnectScreenState();
}

class _ConnectScreenState extends State<ConnectScreen> {
  late final TextEditingController _host =
      TextEditingController(text: widget.client.host.isNotEmpty ? widget.client.host : 'dled.local');

  final List<FoundBox> _found = [];
  bool _looking = false;
  bool _canPick = false;  // Android 17+: the system picker

  @override
  void initState() {
    super.initState();
    if (canDiscover) {
      localNetworkAllowed(ask: false).then((ok) {
        if (ok && mounted) _find();
      });
    }
    canPickBox().then((v) {
      if (mounted && v) setState(() => _canPick = true);
    });
  }

  Future<void> _pick() async {
    final b = await pickBox();
    if (b == null || !mounted) return;
    _host.text = b.address;
    widget.client.connect(b.address);
  }

  @override
  void dispose() {
    _host.dispose();
    super.dispose();
  }

  Future<void> _find() async {
    if (!await localNetworkAllowed() || !mounted) return;
    setState(() {
      _looking = true;
      _found.clear();
    });
    await for (final b in discoverBoxes()) {
      if (mounted) setState(() => _found.add(b));
    }
    if (mounted) setState(() => _looking = false);
  }

  Future<void> _connect() async {
    final h = _host.text.trim();
    if (h.isEmpty) return;
    await localNetworkAllowed();
    if (mounted) widget.client.connect(h);
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: widget.client,
        builder: (context, _) {
          final c = widget.client;
          final status = switch (c.linkState) {
            LinkState.idle => 'Not connected',
            LinkState.connecting => 'Connecting to ${c.host} ...',
            LinkState.connected => 'Connected to ${c.box['name'] ?? c.host}',
            LinkState.lost => 'No answer from ${c.host}: trying again',
          };
          return Scaffold(
            backgroundColor: AppColors.background,
            body: SafeArea(
              child: Column(children: [
                AppTopBar(
                  connected: c.connected,
                  left: const [AppButton('PATCH'), AppButton('OPTIONS')],
                ),
                Expanded(
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(8, 4, 8, 8),
                    child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      Expanded(
                        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                          const Padding(
                            padding: EdgeInsets.fromLTRB(12, 6, 8, 8),
                            child: Text('WCUE LED BOX', style: appHeader),
                          ),
                          AppPanel(
                            padding: const EdgeInsets.all(12),
                            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                              const Text('Address', style: TextStyle(color: AppColors.header, fontSize: 13)),
                              const SizedBox(height: 6),
                              TextField(
                                controller: _host,
                                onSubmitted: (_) => _connect(),
                                style: const TextStyle(color: AppColors.text, fontSize: 16),
                                decoration: const InputDecoration(
                                  isDense: true,
                                  filled: true,
                                  fillColor: Color(0xFF1C1C1C),
                                  border: OutlineInputBorder(),
                                  hintText: 'dled.local or 192.168.1.40',
                                ),
                              ),
                              const SizedBox(height: 12),
                              Text(status, style: const TextStyle(color: AppColors.text, fontSize: 13)),
                            ]),
                          ),
                          if (canDiscover) ...[
                            const SizedBox(height: 10),
                            Padding(
                              padding: const EdgeInsets.fromLTRB(12, 0, 8, 6),
                              child: Text(_looking ? 'FOUND ON THE NETWORK (looking ...)' : 'FOUND ON THE NETWORK',
                                  style: appHeader),
                            ),
                            AppPanel(
                              padding: const EdgeInsets.all(6),
                              child: _found.where((b) => b.role == 'box').isEmpty
                                  ? Padding(
                                      padding: const EdgeInsets.all(8),
                                      child: Text(
                                          _looking
                                              ? 'Looking for WCUE LED Boxes ...'
                                              : _canPick
                                                  ? 'No WCUE LED Box answered: PICK shows the phone\'s own list, or type its address'
                                                  : 'No WCUE LED Box answered: FIND again, or type its address',
                                          style: const TextStyle(color: AppColors.header, fontSize: 12)),
                                    )
                                  : Column(children: [
                                      for (final b in _found.where((b) => b.role == 'box'))
                                        GestureDetector(
                                          onTap: () {
                                            _host.text = b.address;
                                            c.connect(b.address);
                                          },
                                          child: Container(
                                            height: 44,
                                            margin: const EdgeInsets.only(bottom: 3),
                                            padding: const EdgeInsets.symmetric(horizontal: 10),
                                            decoration: BoxDecoration(
                                              color: const Color(0xFF1B232D),
                                              border: Border.all(color: const Color(0xFF5A5E66)),
                                              borderRadius: BorderRadius.circular(5),
                                            ),
                                            child: Row(children: [
                                              Expanded(
                                                child: Text(b.name, style: const TextStyle(color: AppColors.text, fontSize: 14)),
                                              ),
                                              Text('${b.address}  ${b.fw}', style: const TextStyle(color: AppColors.header, fontSize: 12)),
                                            ]),
                                          ),
                                        ),
                                    ]),
                            ),
                            if (_found.any((b) => b.role != 'box')) ...[
                              const Padding(
                                padding: EdgeInsets.fromLTRB(12, 14, 8, 6),
                                child: Text('NOT A WCUE LED BOX', style: appHeader),
                              ),
                              AppPanel(
                                padding: const EdgeInsets.all(6),
                                child: Column(children: [
                                  for (final b in _found.where((b) => b.role != 'box'))
                                    Container(
                                      height: 40,
                                      margin: const EdgeInsets.only(bottom: 3),
                                      padding: const EdgeInsets.symmetric(horizontal: 10),
                                      child: Row(children: [
                                        Expanded(
                                          child: Text('${b.name} (${b.address})',
                                              style: const TextStyle(color: AppColors.header, fontSize: 13)),
                                        ),
                                        Text(b.role == 'node' ? 'a WCUE LED node: connect to its box' : b.role,
                                            style: const TextStyle(color: Color(0x80FFFFFF), fontSize: 11)),
                                      ]),
                                    ),
                                ]),
                              ),
                            ],
                          ],
                        ]),
                      ),
                      const SizedBox(width: 8),
                      Padding(
                        padding: const EdgeInsets.only(top: 38),
                        child: AppButtonGroup(axis: Axis.vertical, children: [
                          AppButton('CONNECT', height: 44, onTap: c.connected ? null : _connect),
                          AppButton('STOP',
                              height: 44, onTap: c.linkState == LinkState.idle ? null : () => c.disconnect()),
                          if (canDiscover) AppButton('FIND', height: 44, onTap: _looking ? null : _find),
                          if (_canPick) AppButton('PICK', height: 44, onTap: c.connected ? null : _pick),
                        ]),
                      ),
                    ]),
                  ),
                ),
              ]),
            ),
          );
        },
      );
}
