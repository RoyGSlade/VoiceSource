import 'package:flutter/material.dart';

import '../state/citadel_ui_controller.dart';

class CitadelPairingScreen extends StatefulWidget {
  const CitadelPairingScreen({
    super.key,
    required this.controller,
  });

  final CitadelUiController controller;

  @override
  State<CitadelPairingScreen> createState() => _CitadelPairingScreenState();
}

class _CitadelPairingScreenState extends State<CitadelPairingScreen> {
  late final TextEditingController _ticketController;
  late final TextEditingController _labelController;

  @override
  void initState() {
    super.initState();
    _ticketController = TextEditingController();
    _labelController = TextEditingController();
  }

  @override
  void dispose() {
    _ticketController.dispose();
    _labelController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: widget.controller,
      builder: (BuildContext context, Widget? child) {
        final bool busy = widget.controller.busy;
        final String? error = widget.controller.lastError;
        return Card(
          margin: EdgeInsets.zero,
          elevation: 0,
          color: Theme.of(context).colorScheme.surface,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(
                widget.controller.personalization.cornerRadius),
            side: BorderSide(
              color:
                  Theme.of(context).colorScheme.primary.withValues(alpha: 0.18),
              width: 1,
            ),
          ),
          child: Padding(
            padding: const EdgeInsets.all(20),
            child: ListView(
              children: <Widget>[
                Text(
                  'Pair New Device',
                  style: Theme.of(context).textTheme.headlineSmall?.copyWith(
                        fontWeight: FontWeight.w800,
                      ),
                ),
                const SizedBox(height: 8),
                Text(
                  'Use ticket + label only. UI does not transmit media bytes.',
                  style: TextStyle(
                    color: Theme.of(context)
                        .colorScheme
                        .onSurface
                        .withValues(alpha: 0.7),
                  ),
                ),
                const SizedBox(height: 20),
                TextField(
                  key: const Key('pairingTicketField'),
                  controller: _ticketController,
                  decoration: const InputDecoration(
                    labelText: 'Pair Ticket',
                    hintText: 'e.g. CITADEL-TICKET-41J8',
                    border: OutlineInputBorder(),
                  ),
                ),
                const SizedBox(height: 16),
                TextField(
                  key: const Key('pairingLabelField'),
                  controller: _labelController,
                  decoration: const InputDecoration(
                    labelText: 'Device Label',
                    hintText: 'e.g. Scout Pixel',
                    border: OutlineInputBorder(),
                  ),
                ),
                const SizedBox(height: 16),
                Wrap(
                  spacing: 10,
                  runSpacing: 10,
                  children: <Widget>[
                    OutlinedButton.icon(
                      key: const Key('pairingIssueTicketButton'),
                      onPressed: busy
                          ? null
                          : () async {
                              await widget.controller.issuePairTicket(
                                deviceLabel: _labelController.text,
                              );
                              final String? issuedCode =
                                  widget.controller.lastPairTicketCode;
                              if (issuedCode != null && issuedCode.isNotEmpty) {
                                _ticketController.text = issuedCode;
                              }
                            },
                      icon: const Icon(Icons.qr_code_2),
                      label: const Text('Issue Ticket'),
                    ),
                    FilledButton.icon(
                      key: const Key('pairingStartButton'),
                      onPressed: busy
                          ? null
                          : () {
                              widget.controller.startPairing(
                                ticketCode: _ticketController.text,
                                deviceLabel: _labelController.text,
                              );
                            },
                      icon: busy
                          ? const SizedBox.square(
                              dimension: 16,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                          : const Icon(Icons.link),
                      label: const Text('Run PAKE Handshake'),
                    ),
                  ],
                ),
                const SizedBox(height: 16),
                if (widget.controller.lastPairTicketJson != null) ...<Widget>[
                  const Text(
                    'Latest Ticket Payload',
                    style: TextStyle(fontWeight: FontWeight.w700),
                  ),
                  const SizedBox(height: 6),
                  SelectableText(
                    widget.controller.lastPairTicketJson!,
                    key: const Key('pairingTicketPayloadText'),
                  ),
                  const SizedBox(height: 12),
                ],
                if (widget.controller.lastPairingAudit != null) ...<Widget>[
                  const Text(
                    'Latest Pairing Audit',
                    style: TextStyle(fontWeight: FontWeight.w700),
                  ),
                  const SizedBox(height: 6),
                  SelectableText(
                    widget.controller.lastPairingAudit!,
                    key: const Key('pairingAuditPayloadText'),
                  ),
                  const SizedBox(height: 12),
                ],
                if (error != null) ...<Widget>[
                  const SizedBox(height: 14),
                  Text(
                    error,
                    key: const Key('pairingErrorText'),
                    style: const TextStyle(
                      color: Color(0xFF9C3C36),
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ],
                const SizedBox(height: 20),
                Text(
                  'Trusted Device Preview',
                  style: Theme.of(context).textTheme.titleMedium?.copyWith(
                        fontWeight: FontWeight.w700,
                      ),
                ),
                const SizedBox(height: 8),
                ...widget.controller.devices.map((DeviceTrustRecord record) {
                  return ListTile(
                    dense: true,
                    contentPadding: EdgeInsets.zero,
                    title: Text(record.deviceId),
                    subtitle: Text('State: ${record.trustState.name}'),
                  );
                }),
                if (widget.controller.devices.isEmpty)
                  const Text(
                    'No devices paired yet.',
                    style: TextStyle(color: Color(0xFF6D7785)),
                  ),
              ],
            ),
          ),
        );
      },
    );
  }
}
