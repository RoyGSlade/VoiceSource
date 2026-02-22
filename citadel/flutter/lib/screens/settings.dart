import 'package:flutter/material.dart';

import '../state/citadel_ui_controller.dart';

class CitadelSettingsScreen extends StatefulWidget {
  const CitadelSettingsScreen({
    super.key,
    required this.controller,
  });

  final CitadelUiController controller;

  @override
  State<CitadelSettingsScreen> createState() => _CitadelSettingsScreenState();
}

class _CitadelSettingsScreenState extends State<CitadelSettingsScreen> {
  late final TextEditingController _ticketController;
  late final TextEditingController _labelController;
  late final TextEditingController _signatureController;
  late final TextEditingController _contactController;
  late final TextEditingController _noteController;

  @override
  void initState() {
    super.initState();
    _ticketController = TextEditingController();
    _labelController = TextEditingController();
    _signatureController = TextEditingController(
      text: widget.controller.personalization.signatureLine,
    );
    _contactController = TextEditingController(text: 'contact-primary');
    _noteController = TextEditingController();
  }

  @override
  void didUpdateWidget(covariant CitadelSettingsScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    final String signature = widget.controller.personalization.signatureLine;
    if (_signatureController.text != signature) {
      _signatureController.text = signature;
      _signatureController.selection = TextSelection.fromPosition(
        TextPosition(offset: _signatureController.text.length),
      );
    }
  }

  @override
  void dispose() {
    _ticketController.dispose();
    _labelController.dispose();
    _signatureController.dispose();
    _contactController.dispose();
    _noteController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: widget.controller,
      builder: (BuildContext context, Widget? child) {
        final CitadelUiController controller = widget.controller;
        final bool compact = controller.personalization.compactMode;
        final EdgeInsets contentPadding = EdgeInsets.all(compact ? 12 : 18);
        return Card(
          margin: EdgeInsets.zero,
          clipBehavior: Clip.antiAlias,
          shape: RoundedRectangleBorder(
            borderRadius:
                BorderRadius.circular(controller.personalization.cornerRadius),
          ),
          child: DefaultTabController(
            length: 5,
            child: Column(
              children: <Widget>[
                const SizedBox(height: 10),
                const TabBar(
                  isScrollable: true,
                  tabAlignment: TabAlignment.start,
                  tabs: <Widget>[
                    Tab(
                      key: Key('settingsTabDevices'),
                      icon: Icon(Icons.devices_other_outlined),
                      text: 'Devices',
                    ),
                    Tab(
                      key: Key('settingsTabAppearance'),
                      icon: Icon(Icons.palette_outlined),
                      text: 'Appearance',
                    ),
                    Tab(
                      key: Key('settingsTabAudio'),
                      icon: Icon(Icons.mic_none_outlined),
                      text: 'Audio',
                    ),
                    Tab(
                      key: Key('settingsTabNotes'),
                      icon: Icon(Icons.note_alt_outlined),
                      text: 'Notes',
                    ),
                    Tab(
                      key: Key('settingsTabAdvanced'),
                      icon: Icon(Icons.tune_outlined),
                      text: 'Advanced',
                    ),
                  ],
                ),
                const Divider(height: 1),
                Expanded(
                  child: TabBarView(
                    children: <Widget>[
                      _buildDevicesTab(controller, contentPadding),
                      _buildAppearanceTab(controller, contentPadding),
                      _buildAudioTab(controller, contentPadding),
                      _buildNotesTab(controller, contentPadding),
                      _buildAdvancedTab(controller, contentPadding),
                    ],
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  Widget _buildDevicesTab(CitadelUiController controller, EdgeInsets padding) {
    final bool busy = controller.busy;
    return ListView(
      padding: padding,
      children: <Widget>[
        _SectionCard(
          title: 'Pair new device',
          subtitle:
              'Issue a one-time ticket and confirm trust in the same flow.',
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              TextField(
                key: const Key('pairingTicketField'),
                controller: _ticketController,
                decoration: const InputDecoration(
                  labelText: 'Pair ticket',
                  hintText: 'e.g. VSP-1',
                ),
              ),
              const SizedBox(height: 12),
              TextField(
                key: const Key('pairingLabelField'),
                controller: _labelController,
                decoration: const InputDecoration(
                  labelText: 'Device name',
                  hintText: 'e.g. Scout Pixel',
                ),
              ),
              const SizedBox(height: 12),
              Wrap(
                spacing: 10,
                runSpacing: 10,
                children: <Widget>[
                  OutlinedButton.icon(
                    key: const Key('pairingIssueTicketButton'),
                    onPressed: busy
                        ? null
                        : () async {
                            await controller.issuePairTicket(
                              deviceLabel: _labelController.text,
                            );
                            final String? issued =
                                controller.lastPairTicketCode;
                            if (issued != null && issued.isNotEmpty) {
                              _ticketController.text = issued;
                            }
                          },
                    icon: const Icon(Icons.confirmation_num_outlined),
                    label: const Text('Issue Ticket'),
                  ),
                  FilledButton.icon(
                    key: const Key('pairingStartButton'),
                    onPressed: busy
                        ? null
                        : () {
                            controller.startPairing(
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
              if (controller.lastPairTicketJson != null) ...<Widget>[
                const SizedBox(height: 12),
                const Text(
                  'Latest ticket payload',
                  style: TextStyle(fontWeight: FontWeight.w700),
                ),
                const SizedBox(height: 6),
                SelectableText(
                  controller.lastPairTicketJson!,
                  key: const Key('pairingTicketPayloadText'),
                ),
              ],
              if (controller.lastPairingAudit != null) ...<Widget>[
                const SizedBox(height: 12),
                const Text(
                  'Latest pairing audit',
                  style: TextStyle(fontWeight: FontWeight.w700),
                ),
                const SizedBox(height: 6),
                SelectableText(
                  controller.lastPairingAudit!,
                  key: const Key('pairingAuditPayloadText'),
                ),
              ],
            ],
          ),
        ),
        const SizedBox(height: 12),
        _SectionCard(
          title: 'Paired devices',
          subtitle:
              'Approve, quarantine, or revoke devices from one place.',
          child: controller.devices.isEmpty
              ? const Text(
                  'No paired devices yet.',
                  key: Key('trustEmptyState'),
                )
              : Column(
                  children: controller.devices.map((DeviceTrustRecord record) {
                    return Padding(
                      padding: const EdgeInsets.only(bottom: 10),
                      child: _DeviceRow(
                        record: record,
                        onAction: (TrustAction action) {
                          controller.applyTrustAction(
                            deviceId: record.deviceId,
                            action: action,
                          );
                        },
                      ),
                    );
                  }).toList(growable: false),
                ),
        ),
      ],
    );
  }

  Widget _buildAppearanceTab(
      CitadelUiController controller, EdgeInsets padding) {
    return ListView(
      padding: padding,
      children: <Widget>[
        _SectionCard(
          title: 'Appearance',
          subtitle: 'Personalize theme, spacing, and typography.',
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: CitadelAccentTheme.values.map((CitadelAccentTheme item) {
                  return ChoiceChip(
                    key: Key('studioTheme-${item.name}'),
                    label: Text(item.name.toUpperCase()),
                    selected: controller.personalization.theme == item,
                    onSelected: (_) => controller.setAccentTheme(item),
                  );
                }).toList(growable: false),
              ),
              const SizedBox(height: 10),
              _SwitchRow(
                label: 'Compact mode',
                description: 'Tighten spacing for smaller screens.',
                value: controller.personalization.compactMode,
                onChanged: controller.setCompactMode,
              ),
              const SizedBox(height: 10),
              _SwitchRow(
                label: 'Motion',
                description: 'Enable transitions and animated state changes.',
                value: controller.personalization.motionEnabled,
                onChanged: controller.setMotionEnabled,
              ),
              const SizedBox(height: 10),
              Text(
                'Type scale ${controller.personalization.fontScale.toStringAsFixed(2)}',
              ),
              Slider(
                key: const Key('settingsFontScaleSlider'),
                value: controller.personalization.fontScale.clamp(0.85, 1.3),
                min: 0.85,
                max: 1.30,
                onChanged: controller.setFontScale,
              ),
              Text(
                'Corner radius ${controller.personalization.cornerRadius.toStringAsFixed(0)}',
              ),
              Slider(
                key: const Key('settingsCornerRadiusSlider'),
                value: controller.personalization.cornerRadius.clamp(10, 28),
                min: 10,
                max: 28,
                onChanged: controller.setCornerRadius,
              ),
              TextField(
                key: const Key('studioSignatureField'),
                controller: _signatureController,
                decoration: const InputDecoration(
                  labelText: 'Signature line',
                  hintText: 'Displayed in the header',
                ),
                onSubmitted: controller.setSignatureLine,
                onChanged: controller.setSignatureLine,
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildAudioTab(CitadelUiController controller, EdgeInsets padding) {
    return ListView(
      padding: padding,
      children: <Widget>[
        _SectionCard(
          title: 'Voice controls',
          subtitle: 'Tune mic behavior without exposing media bytes.',
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: <String>['streaming', 'office', 'headset']
                    .map((String profileId) {
                  return ChoiceChip(
                    key: Key('studioProfile-$profileId'),
                    label: Text(profileId.toUpperCase()),
                    selected: controller.micProfileId == profileId,
                    onSelected: (_) => controller.applyMicProfile(profileId),
                  );
                }).toList(growable: false),
              ),
              const SizedBox(height: 10),
              _SwitchRow(
                label: 'Mute',
                description: 'Input: ${controller.activeInputDevice}',
                value: controller.micMuted,
                onChanged: controller.setMicMute,
              ),
              const SizedBox(height: 10),
              Text('Gain ${controller.micGain.toStringAsFixed(2)}'),
              Slider(
                value: controller.micGain.clamp(0.0, 4.0),
                min: 0,
                max: 4,
                onChanged: controller.setMicGain,
              ),
              Text('Gate ${controller.micGatingSensitivity.toStringAsFixed(2)}'),
              Slider(
                value: controller.micGatingSensitivity.clamp(0.0, 1.0),
                min: 0,
                max: 1,
                onChanged: controller.setMicGating,
              ),
              OutlinedButton.icon(
                key: const Key('studioBindHotkeyButton'),
                onPressed: () => controller.bindHotkey(
                  action: 'push_to_talk',
                  keyChord: 'CTRL+SHIFT+M',
                ),
                icon: const Icon(Icons.keyboard_alt_outlined),
                label: const Text('Bind Push-To-Talk Hotkey'),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildNotesTab(CitadelUiController controller, EdgeInsets padding) {
    return ListView(
      padding: padding,
      children: <Widget>[
        _SectionCard(
          title: 'Contact notes',
          subtitle: 'Store encrypted notes for each contact.',
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              TextField(
                key: const Key('studioContactField'),
                controller: _contactController,
                decoration: const InputDecoration(
                  labelText: 'Contact ID',
                ),
              ),
              const SizedBox(height: 8),
              TextField(
                key: const Key('studioNoteField'),
                controller: _noteController,
                maxLines: 4,
                decoration: const InputDecoration(
                  labelText: 'Encrypted note payload',
                  hintText: '{"runs":[{"text":"..."}]}',
                ),
              ),
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: <Widget>[
                  FilledButton(
                    key: const Key('studioSaveNoteButton'),
                    onPressed: () => controller.saveContactNote(
                      contactId: _contactController.text,
                      noteId:
                          'note-${DateTime.now().microsecondsSinceEpoch.toRadixString(16)}',
                      ciphertext: _noteController.text,
                    ),
                    child: const Text('Save Note'),
                  ),
                  OutlinedButton(
                    key: const Key('studioLoadNotesButton'),
                    onPressed: () =>
                        controller.loadContactNotes(_contactController.text),
                    child: const Text('Load Notes'),
                  ),
                  OutlinedButton(
                    key: const Key('studioSyncOffButton'),
                    onPressed: () => controller.setNoteSyncPolicy(
                      contactId: _contactController.text,
                      enabled: false,
                    ),
                    child: const Text('Sync Off'),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              ...controller
                  .notesForContact(_contactController.text.trim())
                  .map((Map<String, Object?> note) {
                return ListTile(
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  title: Text((note['note_id'] as String? ?? 'note').trim()),
                  subtitle: Text(
                    (note['body_ciphertext'] as String? ?? '').trim(),
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                  ),
                );
              }),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildAdvancedTab(CitadelUiController controller, EdgeInsets padding) {
    return ListView(
      padding: padding,
      children: <Widget>[
        _SectionCard(
          title: 'Status',
          subtitle: 'Readable connection and service state.',
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Text('Connection: ${controller.lineHealthUxLabel}'),
              const SizedBox(height: 4),
              Text('Input device: ${controller.activeInputDevice}'),
              const SizedBox(height: 4),
              Text('Output device: ${controller.activeOutputDevice}'),
              if (controller.lastStudioEvent != null) ...<Widget>[
                const SizedBox(height: 8),
                Text(
                  controller.lastStudioEvent!,
                  key: const Key('studioLastEventText'),
                  style: const TextStyle(fontWeight: FontWeight.w700),
                ),
              ],
              if (controller.lastError != null) ...<Widget>[
                const SizedBox(height: 8),
                Text(
                  controller.lastError!,
                  style: const TextStyle(color: Color(0xFFB0423E)),
                ),
              ],
            ],
          ),
        ),
      ],
    );
  }
}

class _SectionCard extends StatelessWidget {
  const _SectionCard({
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
        border: Border.all(
          color: Theme.of(context).colorScheme.primary.withValues(alpha: 0.20),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Text(
            title,
            style: Theme.of(context).textTheme.titleMedium?.copyWith(
                  fontWeight: FontWeight.w700,
                ),
          ),
          const SizedBox(height: 2),
          Text(
            subtitle,
            style: TextStyle(
              color: Theme.of(context).colorScheme.onSurface.withValues(alpha: 0.7),
            ),
          ),
          const SizedBox(height: 8),
          child,
        ],
      ),
    );
  }
}

class _SwitchRow extends StatelessWidget {
  const _SwitchRow({
    required this.label,
    required this.description,
    required this.value,
    required this.onChanged,
  });

  final String label;
  final String description;
  final bool value;
  final ValueChanged<bool> onChanged;

  @override
  Widget build(BuildContext context) {
    return Row(
      children: <Widget>[
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Text(
                label,
                style: const TextStyle(fontWeight: FontWeight.w700),
              ),
              const SizedBox(height: 2),
              Text(
                description,
                style: TextStyle(
                  color:
                      Theme.of(context).colorScheme.onSurface.withValues(alpha: 0.7),
                ),
              ),
            ],
          ),
        ),
        Switch(
          value: value,
          onChanged: onChanged,
        ),
      ],
    );
  }
}

class _DeviceRow extends StatelessWidget {
  const _DeviceRow({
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
    return Container(
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(10),
        color: stateColor.withValues(alpha: 0.08),
        border: Border.all(color: stateColor.withValues(alpha: 0.40)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Row(
            children: <Widget>[
              Expanded(
                child: Text(
                  record.deviceAlias,
                  style: Theme.of(context).textTheme.titleSmall?.copyWith(
                        fontWeight: FontWeight.w700,
                      ),
                ),
              ),
              Container(
                key: Key('trustState-${record.deviceId}'),
                padding:
                    const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(999),
                  color: stateColor.withValues(alpha: 0.13),
                  border:
                      Border.all(color: stateColor.withValues(alpha: 0.5)),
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
          const SizedBox(height: 4),
          Text('${record.platform} | ${record.deviceId}'),
          const SizedBox(height: 8),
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
      ),
    );
  }
}
