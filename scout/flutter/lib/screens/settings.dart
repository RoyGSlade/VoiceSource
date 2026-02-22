import 'package:flutter/material.dart';

import '../state/scout_ui_controller.dart';

class ScoutSettingsScreen extends StatefulWidget {
  const ScoutSettingsScreen({
    super.key,
    required this.controller,
  });

  final ScoutUiController controller;

  @override
  State<ScoutSettingsScreen> createState() => _ScoutSettingsScreenState();
}

class _ScoutSettingsScreenState extends State<ScoutSettingsScreen> {
  late final TextEditingController _deviceLabelController;
  late final TextEditingController _contactIdController;
  late final TextEditingController _displayNameController;
  late final TextEditingController _noteController;
  bool _online = false;

  @override
  void initState() {
    super.initState();
    _deviceLabelController =
        TextEditingController(text: widget.controller.deviceLabel);
    _contactIdController = TextEditingController(text: 'contact-new');
    _displayNameController = TextEditingController();
    _noteController = TextEditingController();
  }

  @override
  void didUpdateWidget(covariant ScoutSettingsScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (_deviceLabelController.text != widget.controller.deviceLabel) {
      _deviceLabelController.text = widget.controller.deviceLabel;
    }
  }

  @override
  void dispose() {
    _deviceLabelController.dispose();
    _contactIdController.dispose();
    _displayNameController.dispose();
    _noteController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final ScoutUiController controller = widget.controller;
    final bool busy = controller.busy;
    final List<ScoutPairedDevice> pairedDevices = controller.pairedDevices;
    return ListView(
      padding: const EdgeInsets.all(12),
      children: <Widget>[
        _CardShell(
          title: 'Paired Devices',
          subtitle: 'Confirm exactly what this phone is paired to.',
          child: pairedDevices.isEmpty
              ? const Text('No devices paired yet.')
              : Column(
                  children: pairedDevices.map((ScoutPairedDevice item) {
                    return ListTile(
                      key: Key('settingsPaired-${item.deviceId}'),
                      contentPadding: EdgeInsets.zero,
                      title: Text(item.deviceAlias),
                      subtitle: Text(
                        '${item.platform} | ${item.trustState}',
                      ),
                      trailing: Text(item.deviceId),
                    );
                  }).toList(growable: false),
                ),
        ),
        const SizedBox(height: 12),
        _CardShell(
          title: 'Personalization',
          subtitle: 'Set your local labels and appearance preset.',
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              TextField(
                key: const Key('settingsDeviceLabelField'),
                controller: _deviceLabelController,
                decoration: const InputDecoration(
                  labelText: 'This device label',
                  hintText: 'e.g. Game Phone',
                ),
                onSubmitted: controller.setDeviceLabel,
                onChanged: controller.setDeviceLabel,
              ),
              const SizedBox(height: 10),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: const <String>[
                  'Nebula',
                  'Graphite',
                  'Aurora',
                  'Monolith',
                ].map((String preset) {
                  final bool selected = controller.themePreset == preset;
                  return ChoiceChip(
                    key: Key('settingsTheme-$preset'),
                    label: Text(preset),
                    selected: selected,
                    onSelected: (_) => controller.setThemePreset(preset),
                  );
                }).toList(growable: false),
              ),
            ],
          ),
        ),
        const SizedBox(height: 12),
        _CardShell(
          title: 'Contact Draft',
          subtitle: 'Add or update contact cards shown in Chats.',
          child: Column(
            children: <Widget>[
              TextField(
                key: const Key('settingsContactIdField'),
                controller: _contactIdController,
                decoration: const InputDecoration(labelText: 'Contact ID'),
              ),
              const SizedBox(height: 8),
              TextField(
                key: const Key('settingsContactNameField'),
                controller: _displayNameController,
                decoration: const InputDecoration(labelText: 'Display name'),
              ),
              const SizedBox(height: 8),
              TextField(
                key: const Key('settingsContactNoteField'),
                controller: _noteController,
                decoration: const InputDecoration(labelText: 'Note preview'),
              ),
              const SizedBox(height: 8),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('Online'),
                value: _online,
                onChanged: (bool value) {
                  setState(() {
                    _online = value;
                  });
                },
              ),
              const SizedBox(height: 8),
              Row(
                children: <Widget>[
                  Expanded(
                    child: FilledButton(
                      key: const Key('settingsUpsertContactButton'),
                      onPressed: busy
                          ? null
                          : () {
                              controller.upsertContact(
                                contactId: _contactIdController.text,
                                displayName: _displayNameController.text,
                                notePreview: _noteController.text,
                                online: _online,
                              );
                            },
                      child: const Text('Save Contact'),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: OutlinedButton(
                      key: const Key('settingsRefreshButton'),
                      onPressed: busy ? null : controller.refreshProductData,
                      child: const Text('Refresh'),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
        const SizedBox(height: 12),
        _CardShell(
          title: 'Status Help',
          subtitle: 'Human-readable status translations.',
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Text('Connection: ${controller.lineHealthUxLabel}'),
              const SizedBox(height: 4),
              Text('Pairing: ${controller.pairingStatusUx}'),
              const SizedBox(height: 4),
              Text('Session: ${controller.sessionStatusUx}'),
              const SizedBox(height: 4),
              Text('Service: ${controller.foregroundServiceUxLabel}'),
            ],
          ),
        ),
      ],
    );
  }
}

class _CardShell extends StatelessWidget {
  const _CardShell({
    required this.title,
    required this.subtitle,
    required this.child,
  });

  final String title;
  final String subtitle;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(14),
        color: Theme.of(context).colorScheme.surfaceContainerLow,
        border: Border.all(
          color: Theme.of(context).colorScheme.primary.withValues(alpha: 0.35),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Text(
            title,
            style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 18),
          ),
          const SizedBox(height: 4),
          Text(
            subtitle,
            style: TextStyle(
              color: Theme.of(context).colorScheme.onSurface.withValues(alpha: 0.72),
            ),
          ),
          const SizedBox(height: 8),
          child,
        ],
      ),
    );
  }
}
