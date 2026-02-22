import 'package:flutter/material.dart';

import '../state/scout_ui_controller.dart';

class ScoutLineHealthIndicator extends StatelessWidget {
  const ScoutLineHealthIndicator({
    super.key,
    required this.state,
  });

  final ScoutLineHealthState state;

  @override
  Widget build(BuildContext context) {
    final Color background = switch (state) {
      ScoutLineHealthState.online => const Color(0x332ED3AE),
      ScoutLineHealthState.degraded => const Color(0x33F9B85A),
      ScoutLineHealthState.offline => const Color(0x33FF6E8F),
      ScoutLineHealthState.suspendedByOs => const Color(0x336D77FF),
      ScoutLineHealthState.resyncPending => const Color(0x3346A8FF),
    };
    final Color border = switch (state) {
      ScoutLineHealthState.online => const Color(0xFF46D9B2),
      ScoutLineHealthState.degraded => const Color(0xFFF7C571),
      ScoutLineHealthState.offline => const Color(0xFFFF839B),
      ScoutLineHealthState.suspendedByOs => const Color(0xFF9BA7FF),
      ScoutLineHealthState.resyncPending => const Color(0xFF71B8FF),
    };
    final String label = switch (state) {
      ScoutLineHealthState.online => 'Connected',
      ScoutLineHealthState.degraded => 'Limited',
      ScoutLineHealthState.offline => 'Disconnected',
      ScoutLineHealthState.suspendedByOs => 'Paused by device',
      ScoutLineHealthState.resyncPending => 'Syncing',
    };

    return Semantics(
      label: 'Line health status $label',
      child: Container(
        key: const Key('scoutLineHealthChip'),
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        decoration: BoxDecoration(
          color: background,
          borderRadius: BorderRadius.circular(999),
          border: Border.all(color: border),
        ),
        child: Text(
          label,
          style: TextStyle(color: border, fontWeight: FontWeight.w700),
        ),
      ),
    );
  }
}
