import 'package:flutter/material.dart';

import '../pairing/pair_ticket.dart';
import '../state/scout_ui_controller.dart';

class ScoutQrScanScreen extends StatefulWidget {
  const ScoutQrScanScreen({
    super.key,
    this.onTicketConsumed,
    this.controller,
  });

  final Future<void> Function(PairTicket ticket)? onTicketConsumed;
  final ScoutUiController? controller;

  @override
  State<ScoutQrScanScreen> createState() => _ScoutQrScanScreenState();
}

class _ScoutQrScanScreenState extends State<ScoutQrScanScreen> {
  late final TextEditingController _payloadController;
  String? _statusMessage;
  String? _pairedAlias;
  String? _pairedPlatform;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    _payloadController = TextEditingController();
  }

  @override
  void dispose() {
    _payloadController.dispose();
    super.dispose();
  }

  Future<void> _consumePayload() async {
    setState(() {
      _busy = true;
      _statusMessage = null;
      _pairedAlias = null;
      _pairedPlatform = null;
    });
    try {
      final PairTicket ticket =
          PairTicket.parseQrPayload(_payloadController.text);
      if (ticket.isExpired()) {
        throw const FormatException('ticket expired');
      }
      final Future<void> Function(PairTicket ticket)? callback =
          widget.onTicketConsumed;
      if (callback != null) {
        await callback(ticket);
      }
      final List<ScoutPairedDevice> devices =
          widget.controller?.pairedDevices ?? const <ScoutPairedDevice>[];
      final ScoutPairedDevice? paired = devices.isEmpty ? null : devices.last;
      setState(() {
        _statusMessage = paired == null
            ? 'Ticket accepted'
            : 'Paired with ${paired.deviceAlias} on ${paired.platform}';
        _pairedAlias = paired?.deviceAlias ?? 'Trusted desktop';
        _pairedPlatform = paired?.platform ?? 'Unknown platform';
      });
    } catch (error) {
      setState(() {
        _statusMessage = 'Invalid ticket: $error';
        _pairedAlias = null;
        _pairedPlatform = null;
      });
    } finally {
      if (mounted) {
        setState(() {
          _busy = false;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final List<ScoutPairedDevice> devices =
        widget.controller?.pairedDevices ?? const <ScoutPairedDevice>[];
    final ScoutPairedDevice? latestPaired = devices.isEmpty ? null : devices.last;
    final String? pairedAlias = _pairedAlias ?? latestPaired?.deviceAlias;
    final String? pairedPlatform = _pairedPlatform ?? latestPaired?.platform;
    return ListView(
      padding: const EdgeInsets.all(12),
      children: <Widget>[
        const Text(
          'Pair Device',
          style: TextStyle(fontWeight: FontWeight.w800, fontSize: 22),
        ),
        const SizedBox(height: 6),
        Text(
          'Paste ticket payload, validate once, and confirm paired device identity.',
          style: TextStyle(
            color: Theme.of(context).colorScheme.onSurface.withValues(alpha: 0.72),
          ),
        ),
        const SizedBox(height: 12),
        TextField(
          key: const Key('qrPayloadField'),
          controller: _payloadController,
          minLines: 4,
          maxLines: 7,
          decoration: const InputDecoration(
            labelText: 'Ticket payload',
            hintText:
                '{"ticket_id":"...","ticket_code":"...","pake_context":"...","fingerprint":"...","relay_hint":"...","expires_at_unix":1700000000}',
          ),
        ),
        const SizedBox(height: 10),
        FilledButton.icon(
          key: const Key('qrParseButton'),
          onPressed: _busy ? null : _consumePayload,
          icon: const Icon(Icons.qr_code_scanner),
          label: Text(_busy ? 'Validating...' : 'Validate Ticket'),
        ),
        if (_statusMessage != null) ...<Widget>[
          const SizedBox(height: 10),
          Text(
            _statusMessage!,
            key: const Key('qrStatusMessage'),
            style: TextStyle(
              color: _statusMessage!.startsWith('Paired with') ||
                      _statusMessage == 'Ticket accepted'
                  ? const Color(0xFF46D7B0)
                  : const Color(0xFFFF7E90),
              fontWeight: FontWeight.w700,
            ),
          ),
        ],
        if (pairedAlias != null) ...<Widget>[
          const SizedBox(height: 12),
          Container(
            key: const Key('pairedDeviceCard'),
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(14),
              color:
                  Theme.of(context).colorScheme.primaryContainer.withValues(alpha: 0.35),
              border: Border.all(
                color: Theme.of(context).colorScheme.primary.withValues(alpha: 0.45),
              ),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Text(
                  pairedAlias,
                  style: const TextStyle(
                    fontWeight: FontWeight.w800,
                    fontSize: 16,
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  '${pairedPlatform ?? 'Unknown platform'} | '
                  '${latestPaired?.trustState ?? 'pending'}',
                ),
              ],
            ),
          ),
        ],
      ],
    );
  }
}
