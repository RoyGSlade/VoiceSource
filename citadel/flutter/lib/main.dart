import 'dart:io';

import 'package:flutter/widgets.dart';

import 'citadel_app.dart';
import 'daemon/citadel_daemon_api.dart';
import 'state/citadel_ui_controller.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  final String adapterMode =
      Platform.environment['CITADEL_UI_ADAPTER'] ?? 'memory';
  final CitadelDaemonApi daemonApi;
  if (adapterMode.toLowerCase() == 'subprocess') {
    daemonApi = PersistentSubprocessCitadelDaemonApi(
      workingDirectory: Platform.environment['CITADEL_DAEMON_WORKDIR'],
      pythonExecutable: Platform.environment['CITADEL_PYTHON_BIN'] ?? 'python',
    );
  } else {
    daemonApi = InMemoryCitadelDaemonApi();
  }
  final CitadelUiController controller = CitadelUiController(
    daemonApi: daemonApi,
  );
  runApp(CitadelDesktopApp(controller: controller));
}
