import 'package:flutter/material.dart';

import '../state/citadel_ui_controller.dart';

class CitadelTrustScreen extends StatelessWidget {
  const CitadelTrustScreen({
    super.key,
    required this.controller,
  });

  final CitadelUiController controller;

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: controller,
      builder: (BuildContext context, Widget? child) {
        if (controller.devices.isEmpty) {
          return Card(
            margin: EdgeInsets.zero,
            color: Theme.of(context).colorScheme.surface,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(
                  controller.personalization.cornerRadius),
              side: BorderSide(
                color: Theme.of(context)
                    .colorScheme
                    .primary
                    .withValues(alpha: 0.18),
                width: 1,
              ),
            ),
            child: const Center(
              child: Text(
                'No paired devices yet. Run pairing first.',
                key: Key('trustEmptyState'),
                style: TextStyle(
                  color: Color(0xFF33495E),
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          );
        }

        return Card(
          margin: EdgeInsets.zero,
          color: Theme.of(context).colorScheme.surface,
          shape: RoundedRectangleBorder(
            borderRadius:
                BorderRadius.circular(controller.personalization.cornerRadius),
            side: BorderSide(
              color:
                  Theme.of(context).colorScheme.primary.withValues(alpha: 0.18),
              width: 1,
            ),
          ),
          child: ListView.separated(
            padding: const EdgeInsets.all(18),
            itemBuilder: (BuildContext context, int index) {
              final DeviceTrustRecord record = controller.devices[index];
              return _DeviceTrustTile(
                record: record,
                onAction: (TrustAction action) {
                  controller.applyTrustAction(
                    deviceId: record.deviceId,
                    action: action,
                  );
                },
              );
            },
            separatorBuilder: (_, __) => const Divider(height: 16),
            itemCount: controller.devices.length,
          ),
        );
      },
    );
  }
}

class _DeviceTrustTile extends StatelessWidget {
  const _DeviceTrustTile({
    required this.record,
    required this.onAction,
  });

  final DeviceTrustRecord record;
  final ValueChanged<TrustAction> onAction;

  @override
  Widget build(BuildContext context) {
    final Color stateColor = switch (record.trustState) {
      DeviceTrustState.approved => const Color(0xFF2F7D32),
      DeviceTrustState.quarantined => const Color(0xFFA36100),
      DeviceTrustState.revoked => const Color(0xFF99263A),
      DeviceTrustState.pending => const Color(0xFF355176),
    };

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Row(
          children: <Widget>[
            Expanded(
              child: Text(
                record.deviceId,
                style: Theme.of(context).textTheme.titleMedium?.copyWith(
                      fontWeight: FontWeight.w700,
                    ),
              ),
            ),
            Container(
              key: Key('trustState-${record.deviceId}'),
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(999),
                color: stateColor.withValues(alpha: 0.13),
                border: Border.all(color: stateColor.withValues(alpha: 0.5)),
              ),
              child: Text(
                record.trustState.name,
                style: TextStyle(
                  color: stateColor,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
          ],
        ),
        const SizedBox(height: 10),
        Wrap(
          spacing: 10,
          runSpacing: 10,
          children: <Widget>[
            OutlinedButton(
              key: Key('trustApproveButton-${record.deviceId}'),
              onPressed: () => onAction(TrustAction.approve),
              child: const Text('Approve'),
            ),
            OutlinedButton(
              key: Key('trustQuarantineButton-${record.deviceId}'),
              onPressed: () => onAction(TrustAction.quarantine),
              child: const Text('Quarantine'),
            ),
            OutlinedButton(
              key: Key('trustRevokeButton-${record.deviceId}'),
              onPressed: () => onAction(TrustAction.revoke),
              child: const Text('Revoke'),
            ),
          ],
        ),
      ],
    );
  }
}
