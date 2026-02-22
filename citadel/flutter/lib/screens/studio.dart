import 'package:flutter/material.dart';

import '../state/citadel_ui_controller.dart';

class CitadelStudioScreen extends StatefulWidget {
  const CitadelStudioScreen({
    super.key,
    required this.controller,
  });

  final CitadelUiController controller;

  @override
  State<CitadelStudioScreen> createState() => _CitadelStudioScreenState();
}

class _CitadelStudioScreenState extends State<CitadelStudioScreen> {
  late final TextEditingController _signatureController;
  late final TextEditingController _contactController;
  late final TextEditingController _noteController;

  @override
  void initState() {
    super.initState();
    _signatureController = TextEditingController(
      text: widget.controller.personalization.signatureLine,
    );
    _contactController = TextEditingController(text: 'contact-primary');
    _noteController = TextEditingController();
  }

  @override
  void dispose() {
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
        final EdgeInsets panelPadding = EdgeInsets.all(compact ? 12 : 18);

        return Card(
          margin: EdgeInsets.zero,
          clipBehavior: Clip.antiAlias,
          shape: RoundedRectangleBorder(
            borderRadius:
                BorderRadius.circular(controller.personalization.cornerRadius),
          ),
          child: ListView(
            padding: panelPadding,
            children: <Widget>[
              Text(
                'Studio',
                style: Theme.of(context).textTheme.headlineSmall?.copyWith(
                      fontWeight: FontWeight.w800,
                    ),
              ),
              const SizedBox(height: 6),
              Text(
                'Personalize the interface, tune mic behavior, and keep notes local.',
                style: TextStyle(
                  color: Theme.of(context)
                      .colorScheme
                      .onSurface
                      .withValues(alpha: 0.75),
                ),
              ),
              const SizedBox(height: 14),
              _SectionCard(
                title: 'Personalization',
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: CitadelAccentTheme.values
                          .map((CitadelAccentTheme item) {
                        final bool selected =
                            controller.personalization.theme == item;
                        return ChoiceChip(
                          key: Key('studioTheme-${item.name}'),
                          label: Text(item.name.toUpperCase()),
                          selected: selected,
                          onSelected: (_) => controller.setAccentTheme(item),
                        );
                      }).toList(growable: false),
                    ),
                    const SizedBox(height: 10),
                    Row(
                      children: <Widget>[
                        Expanded(
                          child: SwitchListTile(
                            dense: true,
                            contentPadding: EdgeInsets.zero,
                            title: const Text('Compact mode'),
                            value: controller.personalization.compactMode,
                            onChanged: controller.setCompactMode,
                          ),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: SwitchListTile(
                            dense: true,
                            contentPadding: EdgeInsets.zero,
                            title: const Text('Motion'),
                            value: controller.personalization.motionEnabled,
                            onChanged: controller.setMotionEnabled,
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 8),
                    Text(
                        'Type scale ${controller.personalization.fontScale.toStringAsFixed(2)}'),
                    Slider(
                      value: controller.personalization.fontScale,
                      min: 0.85,
                      max: 1.30,
                      onChanged: controller.setFontScale,
                    ),
                    Text(
                        'Corner radius ${controller.personalization.cornerRadius.toStringAsFixed(0)}'),
                    Slider(
                      value: controller.personalization.cornerRadius,
                      min: 10,
                      max: 28,
                      onChanged: controller.setCornerRadius,
                    ),
                    TextField(
                      key: const Key('studioSignatureField'),
                      controller: _signatureController,
                      decoration: const InputDecoration(
                        labelText: 'Signature line',
                        hintText: 'Displayed in the status header',
                      ),
                      onSubmitted: controller.setSignatureLine,
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 12),
              _SectionCard(
                title: 'Mic Controls',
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
                          onSelected: (_) =>
                              controller.applyMicProfile(profileId),
                        );
                      }).toList(growable: false),
                    ),
                    const SizedBox(height: 6),
                    SwitchListTile(
                      dense: true,
                      contentPadding: EdgeInsets.zero,
                      title: const Text('Mute'),
                      subtitle: Text('Input: ${controller.activeInputDevice}'),
                      value: controller.micMuted,
                      onChanged: controller.setMicMute,
                    ),
                    Text('Gain ${controller.micGain.toStringAsFixed(2)}'),
                    Slider(
                      value: controller.micGain.clamp(0.0, 4.0),
                      min: 0,
                      max: 4,
                      onChanged: controller.setMicGain,
                    ),
                    Text(
                        'Gate ${controller.micGatingSensitivity.toStringAsFixed(2)}'),
                    Slider(
                      value: controller.micGatingSensitivity.clamp(0.0, 1.0),
                      min: 0,
                      max: 1,
                      onChanged: controller.setMicGating,
                    ),
                    Align(
                      alignment: Alignment.centerLeft,
                      child: OutlinedButton.icon(
                        key: const Key('studioBindHotkeyButton'),
                        onPressed: () => controller.bindHotkey(
                          action: 'push_to_talk',
                          keyChord: 'CTRL+SHIFT+M',
                        ),
                        icon: const Icon(Icons.keyboard),
                        label: const Text('Bind PTT Hotkey'),
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 12),
              _SectionCard(
                title: 'Contact Notes',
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
                          onPressed: () => controller
                              .loadContactNotes(_contactController.text),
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
                        title:
                            Text((note['note_id'] as String? ?? 'note').trim()),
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
              if (controller.lastStudioEvent != null) ...<Widget>[
                const SizedBox(height: 10),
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
        );
      },
    );
  }
}

class _SectionCard extends StatelessWidget {
  const _SectionCard({
    required this.title,
    required this.child,
  });

  final String title;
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
          const SizedBox(height: 8),
          child,
        ],
      ),
    );
  }
}
