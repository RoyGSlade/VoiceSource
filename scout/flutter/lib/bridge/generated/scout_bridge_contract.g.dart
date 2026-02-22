// GENERATED FILE - DO NOT EDIT.
// Source: scout/flutter_rust_bridge/schema/scout_bridge_contract.json

const Set<String> kScoutSensitiveFieldDenylist = <String>{'audio_bytes', 'raw_audio', 'pcm', 'wave_bytes', 'session_secret', 'private_key', 'ratchet_key'};

const Set<String> kScoutApprovedEventFields = <String>{'citadel_session_id', 'device_id', 'session_active', 'line_health', 'muted', 'gain', 'message_id', 'chat_preview', 'security_boundary', 'handled_command', 'reason', 'pairing_status', 'pairing_status_ux', 'line_health_ux', 'session_status_ux', 'suspended_by_os', 'resync_pending', 'thread_id', 'sync_events', 'has_more', 'latest_sequence_id', 'state_hash', 'checkpoint', 'contacts', 'threads', 'messages', 'active_contact_id', 'paired_devices'};

const Map<String, Set<String>> kScoutAllowedArgsByCommand = <String, Set<String>>{
  'bridge.bootstrap': <String>{'citadel_session_id', 'device_id'},
  'session.start': <String>{'conversation_id'},
  'session.stop': <String>{'reason'},
  'session.open_with_contact': <String>{'contact_id', 'conversation_id'},
  'call.set_mute': <String>{'muted'},
  'call.set_gain': <String>{'gain'},
  'contacts.list': <String>{},
  'contacts.upsert': <String>{'contact_id', 'display_name', 'note_preview', 'avatar_asset', 'online'},
  'chat.send_text': <String>{'conversation_id', 'text'},
  'chat.list_threads': <String>{},
  'chat.load_thread': <String>{'conversation_id'},
  'citadel.sync_state': <String>{'line_health', 'tunnel_healthy'},
  'line_health.snapshot': <String>{},
  'sync.pull_events': <String>{'thread_id', 'from_sequence_id', 'max_events'},
  'sync.ack_checkpoint': <String>{'device_id', 'thread_id', 'sequence_id'},
  'sync.state_hash': <String>{'thread_id'},
  'pairing.consume_ticket': <String>{'ticket_id', 'ticket_code', 'device_id', 'pake_context', 'fingerprint', 'expires_at_unix', 'relay_hint'},
  'pairing.devices': <String>{},
};

const Map<String, Set<String>> kScoutRequiredArgsByCommand = <String, Set<String>>{
  'bridge.bootstrap': <String>{'citadel_session_id', 'device_id'},
  'session.start': <String>{'conversation_id'},
  'session.stop': <String>{'reason'},
  'session.open_with_contact': <String>{'contact_id', 'conversation_id'},
  'call.set_mute': <String>{'muted'},
  'call.set_gain': <String>{'gain'},
  'contacts.list': <String>{},
  'contacts.upsert': <String>{'contact_id', 'display_name', 'online'},
  'chat.send_text': <String>{'conversation_id', 'text'},
  'chat.list_threads': <String>{},
  'chat.load_thread': <String>{'conversation_id'},
  'citadel.sync_state': <String>{'line_health', 'tunnel_healthy'},
  'line_health.snapshot': <String>{},
  'sync.pull_events': <String>{'thread_id', 'from_sequence_id'},
  'sync.ack_checkpoint': <String>{'device_id', 'thread_id', 'sequence_id'},
  'sync.state_hash': <String>{'thread_id'},
  'pairing.consume_ticket': <String>{'ticket_id', 'ticket_code', 'device_id', 'pake_context', 'fingerprint', 'expires_at_unix', 'relay_hint'},
  'pairing.devices': <String>{},
};
