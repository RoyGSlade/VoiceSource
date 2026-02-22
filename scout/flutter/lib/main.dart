import 'dart:async';
import 'dart:io';

import 'package:flutter/widgets.dart';

import 'bridge/scout_bridge_api.dart';
import 'ios_keepalive/ios_keepalive_bridge.dart';
import 'ios_keepalive/ios_keepalive_manager.dart';
import 'security/instance_lock/single_instance_guard.dart';
import 'scout_app.dart';
import 'state/scout_ui_controller.dart';
import 'sync/android_foreground_service_bridge.dart';

SingleInstanceGuard? _instanceGuard;
_InstanceLockLifecycleObserver? _instanceLockLifecycleObserver;

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final bool disableLock =
      Platform.environment['SCOUT_DISABLE_INSTANCE_LOCK']?.trim() == '1';
  if (!disableLock) {
    final String lockPath = (Platform.environment['SCOUT_INSTANCE_LOCK_PATH'] ??
            '${Directory.systemTemp.path}${Platform.pathSeparator}voicesource${Platform.pathSeparator}scout.instance.lock')
        .trim();
    final SingleInstanceGuard guard = SingleInstanceGuard(lockPath);
    try {
      await guard.acquire();
    } on SingleInstanceError {
      exitCode = 12;
      return;
    }
    _instanceGuard = guard;
    _instanceLockLifecycleObserver = _InstanceLockLifecycleObserver(
      onDetached: _releaseInstanceLock,
    );
    WidgetsBinding.instance.addObserver(_instanceLockLifecycleObserver!);
  }

  final ScoutUiController controller = ScoutUiController(
    bridgeApi: _buildBridgeApi(),
    androidForegroundBridge:
        Platform.isAndroid ? const AndroidForegroundServiceBridge() : null,
    iosKeepaliveManager: Platform.isIOS ? IosKeepaliveManager() : null,
    iosKeepaliveBridge: Platform.isIOS ? const IosKeepaliveBridge() : null,
  );
  runApp(ScoutMobileApp(controller: controller));
}

Future<void> _releaseInstanceLock() async {
  final SingleInstanceGuard? guard = _instanceGuard;
  _instanceGuard = null;
  if (guard == null) {
    return;
  }
  await guard.release();
}

class _InstanceLockLifecycleObserver extends WidgetsBindingObserver {
  _InstanceLockLifecycleObserver({required this.onDetached});

  final Future<void> Function() onDetached;

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.detached) {
      return;
    }
    unawaited(onDetached());
  }
}

ScoutFrbBridgeApi _buildBridgeApi() {
  final String mode = (Platform.environment['SCOUT_BRIDGE_MODE'] ?? 'in_memory')
      .trim()
      .toLowerCase();
  if (mode == 'subprocess') {
    final String? configuredRoot =
        Platform.environment['VOICESOURCE_REPO_ROOT'];
    final String workingDirectory =
        configuredRoot == null || configuredRoot.trim().isEmpty
            ? Directory.current.path
            : configuredRoot.trim();
    return SubprocessScoutFrbBridgeApi(
      pythonExecutable: (Platform.environment['SCOUT_PYTHON_BIN'] ??
              Platform.environment['CITADEL_PYTHON_BIN'] ??
              'python')
          .trim(),
      persistentSession: true,
      workingDirectory: workingDirectory,
      sessionId:
          (Platform.environment['SCOUT_SESSION_ID'] ?? 'scout-ui-session')
              .trim(),
      nodeId: (Platform.environment['SCOUT_NODE_ID'] ?? 'scout-ui-node').trim(),
      fingerprint:
          (Platform.environment['SCOUT_FINGERPRINT'] ?? 'trusted-fingerprint')
              .trim(),
      transport:
          (Platform.environment['SCOUT_TRANSPORT'] ?? 'named_pipe').trim(),
      peerId: (Platform.environment['SCOUT_PEER_ID'] ?? 'local-process').trim(),
      sandboxProfile:
          (Platform.environment['SCOUT_SANDBOX_PROFILE'] ?? 'restricted')
              .trim(),
      unlockSecret: (Platform.environment['SCOUT_UNLOCK_SECRET'] ??
              'ui-unlock-secret-12345')
          .trim(),
    );
  }
  return InMemoryScoutFrbBridgeApi();
}
