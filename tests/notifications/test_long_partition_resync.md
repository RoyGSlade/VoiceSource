# Step 5.4 Long-Partition Resync Validation

## Objective
Validate automatic reconnect/resync behavior with monotonic checkpoints and idempotent event application after long partitions.

## Automated Coverage
1. `python -m unittest tests/citadel/test_sync_engine.py -v`
2. `cd scout/flutter && flutter test test/test_resync_manager.dart`
3. `cd scout/flutter && flutter test ../../tests/scout/test_long_partition_resync.dart`

## Scenario Matrix
1. Monotonic sequence append:
   - Enqueue events in daemon sync engine.
   - Expected: sequence IDs strictly increase.
2. Partition recovery pull:
   - Acknowledge stale checkpoint and pull from next sequence.
   - Expected: only missed events returned.
3. Idempotent apply:
   - Apply duplicate event IDs in resync manager.
   - Expected: checkpoint progression without duplicate apply.
4. Flapping network:
   - Repeated offline/online cycles with resync.
   - Expected: no event loss/duplication and stable convergence.
5. Consistency hash:
   - Request thread state hash from daemon.
   - Expected: deterministic hash for identical event history.

## Evidence Artifacts
- Daemon sync engine test output.
- Scout resync manager + long-partition test logs.
- Checkpoint/state hash snapshots from sync status commands.
