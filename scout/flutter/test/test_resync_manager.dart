import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:scout_flutter/sync/resync_manager.dart';

void main() {
  test('resync manager applies events idempotently and converges', () {
    final ResyncManager manager = ResyncManager(random: Random(1));

    manager.markTransportOffline();
    expect(manager.state, ResyncState.offline);

    manager.markTransportOnline(threadIds: const <String>['conversation-main']);
    expect(manager.state, ResyncState.pending);

    manager.beginSync();
    manager.applyEvents(
      threadId: 'conversation-main',
      events: const <ResyncEventRecord>[
        ResyncEventRecord(
          threadId: 'conversation-main',
          sequenceId: 1,
          eventId: 'evt-1',
          payload: <String, Object?>{'body': 'first'},
        ),
        ResyncEventRecord(
          threadId: 'conversation-main',
          sequenceId: 1,
          eventId: 'evt-1',
          payload: <String, Object?>{'body': 'first'},
        ),
        ResyncEventRecord(
          threadId: 'conversation-main',
          sequenceId: 2,
          eventId: 'evt-2',
          payload: <String, Object?>{'body': 'second'},
        ),
      ],
    );
    expect(manager.checkpointForThread('conversation-main'), 2);
    manager.markConverged();
    expect(manager.state, ResyncState.converged);
  });

  test('resync manager computes retry schedule on failure', () {
    DateTime now = DateTime.utc(2026, 2, 21, 20, 0, 0);
    final ResyncManager manager = ResyncManager(
      nowProvider: () => now,
      random: Random(2),
    );
    manager.markTransportOffline();
    manager.markTransportOnline(threadIds: const <String>['conversation-main']);
    manager.beginSync();
    manager.markSyncFailed('network_down');
    expect(manager.state, ResyncState.pending);
    expect(manager.snapshot().nextRetryAt, isNotNull);

    now = manager.snapshot().nextRetryAt!.add(const Duration(milliseconds: 1));
    expect(manager.shouldRetryNow(now: now), isTrue);
  });
}
