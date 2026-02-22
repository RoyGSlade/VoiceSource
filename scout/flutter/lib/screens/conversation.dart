import 'package:flutter/material.dart';

import '../state/scout_ui_controller.dart';

class ScoutConversationScreen extends StatefulWidget {
  const ScoutConversationScreen({
    super.key,
    required this.controller,
    required this.contactId,
    required this.conversationId,
    required this.onBack,
  });

  final ScoutUiController controller;
  final String contactId;
  final String conversationId;
  final VoidCallback onBack;

  @override
  State<ScoutConversationScreen> createState() => _ScoutConversationScreenState();
}

class _ScoutConversationScreenState extends State<ScoutConversationScreen> {
  late final TextEditingController _composerController;

  @override
  void initState() {
    super.initState();
    _composerController = TextEditingController();
  }

  @override
  void dispose() {
    _composerController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final String displayName =
        widget.controller.displayNameForContact(widget.contactId);
    final List<ScoutMessage> messages =
        widget.controller.messagesForConversation(widget.conversationId);
    final bool busy = widget.controller.busy;
    final bool activeSession = widget.controller.sessionActive &&
        widget.controller.activeConversationId == widget.conversationId;
    return Column(
      children: <Widget>[
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 8),
          child: Row(
            children: <Widget>[
              IconButton(
                key: const Key('conversationBackButton'),
                onPressed: widget.onBack,
                icon: const Icon(Icons.arrow_back),
              ),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Text(
                      displayName,
                      key: const Key('conversationTitle'),
                      style: const TextStyle(
                        fontSize: 18,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                    Text(
                      activeSession
                          ? widget.controller.sessionStatusUx
                          : 'Secure chat',
                      style: TextStyle(
                        color: Theme.of(context)
                            .colorScheme
                            .onSurface
                            .withValues(alpha: 0.72),
                      ),
                    ),
                  ],
                ),
              ),
              if (activeSession)
                OutlinedButton(
                  key: const Key('conversationStopSessionButton'),
                  onPressed: busy
                      ? null
                      : () {
                          widget.controller.stopSession();
                        },
                  child: const Text('End Session'),
                )
              else
                FilledButton.tonal(
                  key: const Key('conversationStartSessionButton'),
                  onPressed: busy
                      ? null
                      : () {
                          widget.controller.openSessionWithContact(
                            contactId: widget.contactId,
                            conversationId: widget.conversationId,
                          );
                        },
                  child: const Text('Start Voice'),
                ),
            ],
          ),
        ),
        const Divider(height: 1),
        Expanded(
          child: messages.isEmpty
              ? Center(
                  child: Text(
                    'No messages yet.',
                    style: TextStyle(
                      color: Theme.of(context)
                          .colorScheme
                          .onSurface
                          .withValues(alpha: 0.72),
                    ),
                  ),
                )
              : ListView.builder(
                  key: const Key('conversationMessageList'),
                  reverse: true,
                  padding: const EdgeInsets.all(12),
                  itemCount: messages.length,
                  itemBuilder: (BuildContext context, int index) {
                    final ScoutMessage message =
                        messages[messages.length - 1 - index];
                    final bool outgoing = message.outgoing;
                    return Align(
                      alignment: outgoing
                          ? Alignment.centerRight
                          : Alignment.centerLeft,
                      child: Container(
                        margin: const EdgeInsets.only(bottom: 8),
                        padding: const EdgeInsets.symmetric(
                          horizontal: 12,
                          vertical: 9,
                        ),
                        constraints: const BoxConstraints(maxWidth: 300),
                        decoration: BoxDecoration(
                          color: outgoing
                              ? Theme.of(context)
                                  .colorScheme
                                  .primaryContainer
                                  .withValues(alpha: 0.55)
                              : Theme.of(context).colorScheme.surfaceContainerLow,
                          borderRadius: BorderRadius.circular(14),
                          border: Border.all(
                            color: Theme.of(context)
                                .colorScheme
                                .primary
                                .withValues(alpha: outgoing ? 0.45 : 0.22),
                          ),
                        ),
                        child: Text(message.previewText),
                      ),
                    );
                  },
                ),
        ),
        SafeArea(
          top: false,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(12, 8, 12, 10),
            child: Row(
              children: <Widget>[
                Expanded(
                  child: TextField(
                    key: const Key('conversationComposerField'),
                    controller: _composerController,
                    minLines: 1,
                    maxLines: 4,
                    decoration: const InputDecoration(
                      hintText: 'Write a secure message',
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                FilledButton(
                  key: const Key('conversationSendButton'),
                  onPressed: busy
                      ? null
                      : () async {
                          final String text = _composerController.text.trim();
                          if (text.isEmpty) {
                            return;
                          }
                          await widget.controller.sendChatText(
                            conversationId: widget.conversationId,
                            text: text,
                          );
                          if (!mounted) {
                            return;
                          }
                          _composerController.clear();
                        },
                  child: const Text('Send'),
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }
}
