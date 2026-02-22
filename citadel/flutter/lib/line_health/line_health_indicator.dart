import 'package:flutter/material.dart';

import '../state/citadel_ui_controller.dart';

class LineHealthIndicator extends StatelessWidget {
  const LineHealthIndicator({
    super.key,
    required this.state,
  });

  final LineHealthState state;

  @override
  Widget build(BuildContext context) {
    final (String label, Color color, IconData icon) = switch (state) {
      LineHealthState.online => (
          'Online',
          const Color(0xFF2E7D32),
          Icons.sync_alt
        ),
      LineHealthState.degraded => (
          'Degraded',
          const Color(0xFFC77800),
          Icons.network_check,
        ),
      LineHealthState.offline => (
          'Disconnected',
          const Color(0xFFB23A48),
          Icons.portable_wifi_off
        ),
      LineHealthState.suspendedByOs => (
          'Suspended by OS',
          const Color(0xFF5A6774),
          Icons.pause_circle_filled,
        ),
      LineHealthState.resyncPending => (
          'Resync Pending',
          const Color(0xFF2E5FA0),
          Icons.sync_problem,
        ),
    };

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.14),
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: color.withValues(alpha: 0.55)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          Icon(icon, size: 16, color: color),
          const SizedBox(width: 8),
          Text(
            'Line $label',
            style: TextStyle(
              color: color,
              fontWeight: FontWeight.w700,
              letterSpacing: 0.2,
            ),
          ),
        ],
      ),
    );
  }
}
