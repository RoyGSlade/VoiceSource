"""Phase 7 typed audio control command mapping and redacted state handling."""

from __future__ import annotations

import hashlib
import re
from dataclasses import dataclass
from typing import Any, Mapping

_KEY_CHORD_PATTERN = re.compile(r"^[A-Za-z0-9+_-]{2,32}$")


class AudioCommandError(ValueError):
    """Raised when mic control command payloads violate typed constraints."""


@dataclass(frozen=True)
class MicProfile:
    profile_id: str
    display_name: str
    gain: float
    gating_sensitivity: float
    push_to_talk: bool

    def to_payload(self) -> dict[str, Any]:
        return {
            "profile_id": self.profile_id,
            "display_name": self.display_name,
            "gain": round(self.gain, 4),
            "gating_sensitivity": round(self.gating_sensitivity, 4),
            "push_to_talk": self.push_to_talk,
        }


@dataclass(frozen=True)
class MicCommandResult:
    command: str
    state: dict[str, Any]
    event: dict[str, Any]


class AudioCommandMapper:
    """Typed command parser for mic/device controls and profile orchestration."""

    _SUPPORTED_COMMANDS = {
        "audio.devices.list",
        "audio.devices.select",
        "audio.mute.set",
        "audio.gain.set",
        "audio.gating.set",
        "audio.profile.list",
        "audio.profile.apply",
        "audio.hotkey.bind",
        "audio.test_tone.trigger",
        "audio.state",
    }

    def __init__(self) -> None:
        self._profiles: dict[str, MicProfile] = {
            "streaming": MicProfile(
                profile_id="streaming",
                display_name="Streaming",
                gain=1.35,
                gating_sensitivity=0.42,
                push_to_talk=False,
            ),
            "office": MicProfile(
                profile_id="office",
                display_name="Office",
                gain=1.05,
                gating_sensitivity=0.55,
                push_to_talk=False,
            ),
            "headset": MicProfile(
                profile_id="headset",
                display_name="Headset",
                gain=1.15,
                gating_sensitivity=0.34,
                push_to_talk=True,
            ),
        }
        self._active_profile_id = "office"
        self._muted = False
        self._gain = self._profiles[self._active_profile_id].gain
        self._gating_sensitivity = self._profiles[self._active_profile_id].gating_sensitivity
        self._push_to_talk = self._profiles[self._active_profile_id].push_to_talk
        self._hotkeys: dict[str, str] = {"push_to_talk": "CTRL+SHIFT+M"}
        self._devices = {
            "input-default",
            "input-usb",
            "output-default",
            "output-headset",
        }
        self._active_input_device = "input-default"
        self._active_output_device = "output-default"
        self._audit_log: list[dict[str, Any]] = []

    def execute(self, command: str, args: Mapping[str, Any]) -> MicCommandResult:
        normalized_command = command.strip().lower()
        if normalized_command not in self._SUPPORTED_COMMANDS:
            raise AudioCommandError(f"unsupported audio command `{command}`")

        normalized_args = self._normalize_args(args)
        state_before = self.state_snapshot()
        event: dict[str, Any]
        if normalized_command == "audio.devices.list":
            event = {"devices": self._redacted_device_inventory()}
        elif normalized_command == "audio.devices.select":
            event = self._apply_device_selection(normalized_args)
        elif normalized_command == "audio.mute.set":
            value = _required_bool(normalized_args, "muted")
            self._muted = value
            event = {"muted": self._muted}
        elif normalized_command == "audio.gain.set":
            value = _required_float(normalized_args, "gain", minimum=0.0, maximum=4.0)
            self._gain = value
            event = {"gain": round(value, 4)}
        elif normalized_command == "audio.gating.set":
            value = _required_float(
                normalized_args, "sensitivity", minimum=0.0, maximum=1.0
            )
            self._gating_sensitivity = value
            event = {"gating_sensitivity": round(value, 4)}
        elif normalized_command == "audio.profile.list":
            event = {"profiles": [profile.to_payload() for profile in self._profiles.values()]}
        elif normalized_command == "audio.profile.apply":
            event = self._apply_profile(normalized_args)
        elif normalized_command == "audio.hotkey.bind":
            event = self._bind_hotkey(normalized_args)
        elif normalized_command == "audio.test_tone.trigger":
            hz = _required_int(normalized_args, "tone_hz", minimum=120, maximum=4_000)
            duration_ms = _required_int(
                normalized_args,
                "duration_ms",
                minimum=30,
                maximum=5_000,
            )
            event = {"tone_hz": hz, "duration_ms": duration_ms}
        else:
            event = {}

        state_after = self.state_snapshot()
        self._append_audit(
            command=normalized_command,
            state_before=state_before,
            state_after=state_after,
            event=event,
        )
        return MicCommandResult(
            command=normalized_command,
            state=state_after,
            event=event,
        )

    def state_snapshot(self) -> dict[str, Any]:
        return {
            "active_profile_id": self._active_profile_id,
            "muted": self._muted,
            "gain": round(self._gain, 4),
            "gating_sensitivity": round(self._gating_sensitivity, 4),
            "push_to_talk": self._push_to_talk,
            "hotkeys": dict(self._hotkeys),
            "active_input_device": _redact_identifier(self._active_input_device),
            "active_output_device": _redact_identifier(self._active_output_device),
        }

    def audit_snapshot(self, limit: int = 64) -> list[dict[str, Any]]:
        bounded = max(1, min(512, limit))
        return list(self._audit_log[-bounded:])

    def _apply_profile(self, args: Mapping[str, Any]) -> dict[str, Any]:
        profile_id = _required_text(args, "profile_id")
        profile = self._profiles.get(profile_id)
        if profile is None:
            raise AudioCommandError(f"unknown profile `{profile_id}`")
        self._active_profile_id = profile.profile_id
        self._gain = profile.gain
        self._gating_sensitivity = profile.gating_sensitivity
        self._push_to_talk = profile.push_to_talk
        return {"profile": profile.to_payload()}

    def _bind_hotkey(self, args: Mapping[str, Any]) -> dict[str, Any]:
        action = _required_text(args, "action")
        if action not in {"push_to_talk", "toggle_mute"}:
            raise AudioCommandError("hotkey action must be `push_to_talk` or `toggle_mute`")
        key_chord = _required_text(args, "key_chord").upper()
        if not _KEY_CHORD_PATTERN.match(key_chord):
            raise AudioCommandError("key_chord contains unsupported characters")
        for existing_action, existing_chord in self._hotkeys.items():
            if existing_action != action and existing_chord == key_chord:
                raise AudioCommandError(
                    f"key_chord conflict with action `{existing_action}`"
                )
        self._hotkeys[action] = key_chord
        return {"hotkeys": dict(self._hotkeys)}

    def _apply_device_selection(self, args: Mapping[str, Any]) -> dict[str, Any]:
        input_device = _required_text(args, "input_device_id")
        output_device = _required_text(args, "output_device_id")
        if input_device not in self._devices:
            raise AudioCommandError(f"unknown input_device_id `{input_device}`")
        if output_device not in self._devices:
            raise AudioCommandError(f"unknown output_device_id `{output_device}`")
        self._active_input_device = input_device
        self._active_output_device = output_device
        return {
            "active_input_device": _redact_identifier(input_device),
            "active_output_device": _redact_identifier(output_device),
        }

    def _append_audit(
        self,
        *,
        command: str,
        state_before: Mapping[str, Any],
        state_after: Mapping[str, Any],
        event: Mapping[str, Any],
    ) -> None:
        self._audit_log.append(
            {
                "command": command,
                "state_before": dict(state_before),
                "state_after": dict(state_after),
                "event": dict(event),
            }
        )
        if len(self._audit_log) > 1_024:
            self._audit_log = self._audit_log[-1_024:]

    def _normalize_args(self, args: Mapping[str, Any]) -> dict[str, Any]:
        if not isinstance(args, Mapping):
            raise AudioCommandError("audio command args must be a mapping")
        payload = dict(args)
        for key in payload:
            if not isinstance(key, str):
                raise AudioCommandError("audio command args require string keys")
            if key.strip().lower() in {"device_name", "raw_stats", "pcm"}:
                raise AudioCommandError(
                    f"forbidden audio metadata field `{key}` in command payload"
                )
        return payload

    def _redacted_device_inventory(self) -> list[dict[str, Any]]:
        entries = []
        for device_id in sorted(self._devices):
            entries.append(
                {
                    "device_id": _redact_identifier(device_id),
                    "kind": "input" if device_id.startswith("input-") else "output",
                    "is_active": device_id
                    in {self._active_input_device, self._active_output_device},
                }
            )
        return entries


def _redact_identifier(value: str) -> str:
    normalized = value.strip()
    digest = hashlib.blake2s(normalized.encode("utf-8"), digest_size=8).hexdigest()
    return f"id:{digest}"


def _required_text(payload: Mapping[str, Any], key: str) -> str:
    value = payload.get(key)
    if not isinstance(value, str) or not value.strip():
        raise AudioCommandError(f"`{key}` must be a non-empty string")
    return value.strip().lower()


def _required_bool(payload: Mapping[str, Any], key: str) -> bool:
    value = payload.get(key)
    if not isinstance(value, bool):
        raise AudioCommandError(f"`{key}` must be a bool")
    return value


def _required_int(payload: Mapping[str, Any], key: str, *, minimum: int, maximum: int) -> int:
    value = payload.get(key)
    if not isinstance(value, int):
        raise AudioCommandError(f"`{key}` must be an integer")
    if value < minimum or value > maximum:
        raise AudioCommandError(f"`{key}` must be between {minimum} and {maximum}")
    return value


def _required_float(
    payload: Mapping[str, Any],
    key: str,
    *,
    minimum: float,
    maximum: float,
) -> float:
    value = payload.get(key)
    if isinstance(value, int):
        value = float(value)
    if not isinstance(value, float):
        raise AudioCommandError(f"`{key}` must be a float")
    if value < minimum or value > maximum:
        raise AudioCommandError(f"`{key}` must be between {minimum} and {maximum}")
    return value
