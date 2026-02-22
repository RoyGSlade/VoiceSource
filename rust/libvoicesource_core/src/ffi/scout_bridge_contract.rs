// GENERATED FILE - DO NOT EDIT.
// Source: scout/flutter_rust_bridge/schema/scout_bridge_contract.json

pub const SCOUT_COMMAND_NAMES: &[&str] = &[
    "bridge.bootstrap",
    "session.start",
    "session.stop",
    "call.set_mute",
    "call.set_gain",
    "chat.send_text",
    "citadel.sync_state",
    "line_health.snapshot",
    "sync.pull_events",
    "sync.ack_checkpoint",
    "sync.state_hash",
    "pairing.consume_ticket",
];

pub const SCOUT_SENSITIVE_FIELD_DENYLIST: &[&str] = &[
    "audio_bytes",
    "raw_audio",
    "pcm",
    "wave_bytes",
    "session_secret",
    "private_key",
    "ratchet_key",
];

pub const SCOUT_APPROVED_EVENT_FIELDS: &[&str] = &[
    "citadel_session_id",
    "device_id",
    "session_active",
    "line_health",
    "muted",
    "gain",
    "message_id",
    "chat_preview",
    "security_boundary",
    "handled_command",
    "reason",
    "pairing_status",
    "line_health_ux",
    "suspended_by_os",
    "resync_pending",
    "thread_id",
    "sync_events",
    "has_more",
    "latest_sequence_id",
    "state_hash",
    "checkpoint",
];
