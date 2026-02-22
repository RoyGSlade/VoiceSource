import 'package:flutter/material.dart';

import '../state/scout_ui_controller.dart';

class ScoutChatScreen extends StatelessWidget {
  const ScoutChatScreen({
    super.key,
    required this.controller,
    required this.onOpenConversation,
  });

  final ScoutUiController controller;
  final Future<void> Function({
    required ScoutContact contact,
    required String conversationId,
  }) onOpenConversation;

  @override
  Widget build(BuildContext context) {
    final List<ScoutContact> contacts = controller.contacts;
    if (contacts.isEmpty) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            const Icon(Icons.people_alt_outlined, size: 44),
            const SizedBox(height: 8),
            const Text(
              'No contacts yet',
              style: TextStyle(fontWeight: FontWeight.w700),
            ),
            const SizedBox(height: 6),
            Text(
              'Pair a device first, then add contacts in settings.',
              style: TextStyle(
                color:
                    Theme.of(context).colorScheme.onSurface.withValues(alpha: 0.72),
              ),
            ),
          ],
        ),
      );
    }
    return RefreshIndicator(
      onRefresh: controller.refreshProductData,
      child: ListView.separated(
        padding: const EdgeInsets.all(12),
        itemCount: contacts.length,
        separatorBuilder: (_, __) => const SizedBox(height: 10),
        itemBuilder: (BuildContext context, int index) {
          final ScoutContact contact = contacts[index];
          final ScoutThreadSummary? thread =
              controller.threadForContact(contact.contactId);
          final String conversationId =
              controller.conversationIdForContact(contact.contactId);
          final bool isActive = controller.activeContactId == contact.contactId;
          return InkWell(
            key: Key('chatContactCard-${contact.contactId}'),
            borderRadius: BorderRadius.circular(16),
            onTap: () async {
              await onOpenConversation(
                contact: contact,
                conversationId: conversationId,
              );
            },
            child: Ink(
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(16),
                border: Border.all(
                  color: isActive
                      ? Theme.of(context).colorScheme.primary
                      : Theme.of(context)
                          .colorScheme
                          .primary
                          .withValues(alpha: 0.25),
                ),
                color: isActive
                    ? Theme.of(context)
                        .colorScheme
                        .primaryContainer
                        .withValues(alpha: 0.40)
                    : Theme.of(context).colorScheme.surfaceContainerLow,
              ),
              child: Row(
                children: <Widget>[
                  Stack(
                    clipBehavior: Clip.none,
                    children: <Widget>[
                      CircleAvatar(
                        radius: 24,
                        backgroundColor: Theme.of(context)
                            .colorScheme
                            .primary
                            .withValues(alpha: 0.16),
                        child: Text(
                          contact.displayName.characters.first.toUpperCase(),
                          style: const TextStyle(fontWeight: FontWeight.w800),
                        ),
                      ),
                      Positioned(
                        right: -1,
                        bottom: -1,
                        child: Container(
                          width: 11,
                          height: 11,
                          decoration: BoxDecoration(
                            shape: BoxShape.circle,
                            color: contact.online
                                ? const Color(0xFF2E7D32)
                                : const Color(0xFF9A9EAB),
                            border: Border.all(
                              color: Theme.of(context).colorScheme.surface,
                              width: 1.6,
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: <Widget>[
                        Text(
                          contact.displayName,
                          style: const TextStyle(
                            fontSize: 16,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                        if (contact.notePreview.trim().isNotEmpty) ...<Widget>[
                          const SizedBox(height: 2),
                          Text(
                            contact.notePreview.trim(),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              color: Theme.of(context)
                                  .colorScheme
                                  .onSurface
                                  .withValues(alpha: 0.72),
                            ),
                          ),
                        ],
                        if (thread != null) ...<Widget>[
                          const SizedBox(height: 4),
                          Text(
                            thread.lastPreview.isEmpty
                                ? 'No messages yet'
                                : thread.lastPreview,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              color: Theme.of(context)
                                  .colorScheme
                                  .onSurface
                                  .withValues(alpha: 0.82),
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                  if (thread != null && thread.unreadCount > 0)
                    Container(
                      key: Key('chatUnread-${contact.contactId}'),
                      padding: const EdgeInsets.symmetric(
                        horizontal: 8,
                        vertical: 4,
                      ),
                      decoration: BoxDecoration(
                        color: Theme.of(context).colorScheme.primary,
                        borderRadius: BorderRadius.circular(999),
                      ),
                      child: Text(
                        thread.unreadCount.toString(),
                        style: TextStyle(
                          color: Theme.of(context).colorScheme.onPrimary,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }
}
