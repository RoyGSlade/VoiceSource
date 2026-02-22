import 'package:flutter/material.dart';

import '../ios_keepalive/ios_keepalive_manager.dart';
import '../line_health/line_health_telemetry.dart';
import '../state/scout_ui_controller.dart';
import '../sync/foreground_service_manager.dart';
import '../sync/resync_manager.dart';

class ScoutSessionScreen extends StatelessWidget {
  const ScoutSessionScreen({
    super.key,
    required this.controller,
  });

  final ScoutUiController controller;

  @override
  Widget build(BuildContext context) {
    final bool busy = controller.busy;
    final ScoutContact? activeContact = controller.activeContact;
    final bool activeSession = controller.sessionActive;
    return ListView(
      padding: const EdgeInsets.all(12),
      children: <Widget>[
        _SessionCard(
          controller: controller,
          activeContact: activeContact,
        ),
        const SizedBox(height: 12),
        if (!activeSession) ...<Widget>[
          _RecentSessionsCard(controller: controller),
          const SizedBox(height: 12),
          _JoinableCard(controller: controller),
          const SizedBox(height: 12),
        ],
        _DiagnosticsCard(
          controller: controller,
          busy: busy,
        ),
      ],
    );
  }
}

class _SessionCard extends StatelessWidget {
  const _SessionCard({
    required this.controller,
    required this.activeContact,
  });

  final ScoutUiController controller;
  final ScoutContact? activeContact;

  @override
  Widget build(BuildContext context) {
    final bool active = controller.sessionActive;
    return Container(
      key: const Key('sessionPrimaryCard'),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(16),
        color: Theme.of(context).colorScheme.surfaceContainerLow,
        border: Border.all(
          color: Theme.of(context).colorScheme.primary.withValues(alpha: 0.4),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Text(
            active ? 'Live Session' : 'No Active Session',
            style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w800),
          ),
          const SizedBox(height: 6),
          Text(
            active
                ? '${controller.sessionStatusUx} with ${activeContact?.displayName ?? controller.displayNameForContact(controller.activeContactId)}'
                : 'Open a conversation from Chats to start voice.',
            style: TextStyle(
              color: Theme.of(context).colorScheme.onSurface.withValues(alpha: 0.76),
            ),
          ),
          const SizedBox(height: 10),
          Row(
            children: <Widget>[
              Expanded(
                child: FilledButton.icon(
                  key: const Key('sessionStopButton'),
                  onPressed: !active || controller.busy
                      ? null
                      : () => controller.stopSession(),
                  icon: const Icon(Icons.call_end_outlined),
                  label: const Text('Stop Session'),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: OutlinedButton.icon(
                  key: const Key('sessionMuteSwitch'),
                  onPressed: controller.busy
                      ? null
                      : () => controller.setMuted(!controller.muted),
                  icon: Icon(
                    controller.muted ? Icons.mic_off : Icons.mic,
                  ),
                  label: Text(controller.muted ? 'Unmute' : 'Mute'),
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          Text('Gain ${controller.gain.toStringAsFixed(2)}'),
          Slider(
            key: const Key('sessionGainSlider'),
            value: controller.gain.clamp(0.0, 2.0),
            min: 0.0,
            max: 2.0,
            divisions: 20,
            onChanged: controller.busy ? null : controller.setGain,
          ),
        ],
      ),
    );
  }
}

class _RecentSessionsCard extends StatelessWidget {
  const _RecentSessionsCard({required this.controller});

  final ScoutUiController controller;

  @override
  Widget build(BuildContext context) {
    final List<ScoutSessionRecord> sessions = controller.sessionHistory.reversed
        .take(5)
        .toList(growable: false);
    return Container(
      key: const Key('sessionHistoryCard'),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(16),
        color: Theme.of(context).colorScheme.surfaceContainerLow,
        border: Border.all(
          color: Theme.of(context).colorScheme.primary.withValues(alpha: 0.3),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          const Text(
            'Recent Sessions',
            style: TextStyle(fontWeight: FontWeight.w800, fontSize: 16),
          ),
          const SizedBox(height: 8),
          if (sessions.isEmpty)
            const Text('No previous sessions')
          else
            ...sessions.map((ScoutSessionRecord record) {
              final String displayName =
                  controller.displayNameForContact(record.contactId);
              final DateTime started =
                  DateTime.fromMillisecondsSinceEpoch(record.startedAtUnix * 1000);
              final String endedText = record.endedAtUnix == null
                  ? 'active'
                  : DateTime.fromMillisecondsSinceEpoch(
                          record.endedAtUnix! * 1000)
                      .toLocal()
                      .toString();
              return Padding(
                padding: const EdgeInsets.only(bottom: 6),
                child: Text(
                  '$displayName | ${started.toLocal()} -> $endedText',
                  style: TextStyle(
                    color: Theme.of(context)
                        .colorScheme
                        .onSurface
                        .withValues(alpha: 0.82),
                  ),
                ),
              );
            }),
        ],
      ),
    );
  }
}

class _JoinableCard extends StatelessWidget {
  const _JoinableCard({required this.controller});

  final ScoutUiController controller;

  @override
  Widget build(BuildContext context) {
    final List<ScoutThreadSummary> threads = controller.threads;
    return Container(
      key: const Key('sessionJoinableCard'),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(16),
        color: Theme.of(context).colorScheme.surfaceContainerLow,
        border: Border.all(
          color: Theme.of(context).colorScheme.primary.withValues(alpha: 0.3),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          const Text(
            'Joinable Conversations',
            style: TextStyle(fontWeight: FontWeight.w800, fontSize: 16),
          ),
          const SizedBox(height: 8),
          if (threads.isEmpty)
            const Text('No conversations available')
          else
            ...threads.take(4).map((ScoutThreadSummary thread) {
              final String label =
                  controller.displayNameForContact(thread.contactId);
              return Padding(
                padding: const EdgeInsets.only(bottom: 6),
                child: Row(
                  children: <Widget>[
                    Expanded(child: Text(label)),
                    FilledButton.tonal(
                      key: Key('sessionOpenWith-${thread.contactId}'),
                      onPressed: controller.busy
                          ? null
                          : () {
                              controller.openSessionWithContact(
                                contactId: thread.contactId,
                                conversationId: thread.conversationId,
                              );
                            },
                      child: const Text('Join'),
                    ),
                  ],
                ),
              );
            }),
        ],
      ),
    );
  }
}

class _DiagnosticsCard extends StatelessWidget {
  const _DiagnosticsCard({
    required this.controller,
    required this.busy,
  });

  final ScoutUiController controller;
  final bool busy;

  @override
  Widget build(BuildContext context) {
    final ForegroundServiceSnapshot service = controller.serviceSnapshot;
    final IosKeepaliveSnapshot? iosKeepalive = controller.iosKeepaliveSnapshot;
    final ResyncSnapshot resync = controller.resyncSnapshot;
    final List<LineHealthTelemetryEvent> telemetry =
        controller.lineHealthTelemetryEvents;
    final LineHealthTelemetryEvent? latestTelemetry =
        telemetry.isEmpty ? null : telemetry.last;

    return Container(
      key: const Key('diagnosticsCard'),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(16),
        color: Theme.of(context).colorScheme.surfaceContainerLow,
        border: Border.all(
          color: Theme.of(context).colorScheme.primary.withValues(alpha: 0.25),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Row(
            children: <Widget>[
              const Expanded(
                child: Text(
                  'Diagnostics',
                  style: TextStyle(fontWeight: FontWeight.w800, fontSize: 16),
                ),
              ),
              TextButton(
                key: const Key('toggleDiagnosticsButton'),
                onPressed: () {
                  controller.setDiagnosticsVisible(!controller.showDiagnostics);
                },
                child: Text(
                  controller.showDiagnostics ? 'Hide' : 'Show',
                ),
              ),
            ],
          ),
          if (!controller.showDiagnostics)
            Text(
              'Enable diagnostics for heartbeat/resync controls.',
              style: TextStyle(
                color: Theme.of(context)
                    .colorScheme
                    .onSurface
                    .withValues(alpha: 0.72),
              ),
            ),
          if (controller.showDiagnostics) ...<Widget>[
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: <Widget>[
                FilledButton.tonal(
                  key: const Key('serviceStartButton'),
                  onPressed:
                      busy ? null : () async => controller.startForegroundService(),
                  child: const Text('Start Service'),
                ),
                OutlinedButton(
                  key: const Key('serviceStopButton'),
                  onPressed:
                      busy ? null : () async => controller.stopForegroundService(),
                  child: const Text('Stop Service'),
                ),
                OutlinedButton(
                  key: const Key('serviceHeartbeatButton'),
                  onPressed: busy ? null : controller.serviceHeartbeat,
                  child: const Text('Heartbeat'),
                ),
                OutlinedButton(
                  key: const Key('serviceTickButton'),
                  onPressed: busy ? null : controller.serviceTick,
                  child: const Text('Tick'),
                ),
                OutlinedButton(
                  key: const Key('serviceFailureButton'),
                  onPressed: busy
                      ? null
                      : () => controller.markServiceTransportFailure(
                            'manual_failure',
                          ),
                  child: const Text('Simulate Failure'),
                ),
                OutlinedButton(
                  key: const Key('resyncNowButton'),
                  onPressed: busy ? null : () => controller.runResyncNow(),
                  child: const Text('Run Resync'),
                ),
              ],
            ),
            const SizedBox(height: 8),
            Text(
              'Service: ${service.state.name} | misses ${service.missedHeartbeats} | reconnects ${service.reconnectAttempts}',
              key: const Key('serviceStateLine'),
            ),
            Text(
              'Resync: ${resync.state.name} | retry ${resync.retryAttempts}',
              key: const Key('resyncStateLine'),
            ),
            if (iosKeepalive != null)
              Text(
                'iOS keepalive: ${iosKeepalive.state.name}',
                key: const Key('iosKeepaliveStateLine'),
              ),
            Text(
              'Line telemetry events: ${telemetry.length}',
              key: const Key('lineHealthTelemetryCountLine'),
            ),
            if (latestTelemetry != null)
              Text(
                'Latest: ${latestTelemetry.state} via ${latestTelemetry.source}',
                key: const Key('lineHealthTelemetryLatestLine'),
              ),
            const SizedBox(height: 8),
            SwitchListTile(
              key: const Key('memoryPressureSwitch'),
              title: const Text('Memory pressure mode'),
              subtitle:
                  const Text('Purges sensitive volatile cache when enabled'),
              value: controller.memoryPressureActive,
              onChanged: busy ? null : controller.setMemoryPressureActive,
            ),
            Text(
              'Volatile cache entries: ${controller.volatileCacheSnapshot.totalEntries}',
              key: const Key('volatileCacheSnapshotLine'),
            ),
            OutlinedButton(
              key: const Key('volatilePurgeExpiredButton'),
              onPressed: busy ? null : controller.purgeExpiredVolatileState,
              child: const Text('Purge Expired Cache Entries'),
            ),
          ],
        ],
      ),
    );
  }
}
