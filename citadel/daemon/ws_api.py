"""Citadel command/event API schema validation and protobuf wire helpers."""

from __future__ import annotations

import json
from dataclasses import dataclass, field
from typing import Any, Mapping
from uuid import uuid4

from google.protobuf.message import DecodeError

from citadel.daemon.generated import daemon_wire_pb2

_ALLOWED_COMMAND_FIELDS = {"command", "request_id", "args", "capability_token"}
_SCHEMA_VERSION = 1
_COMMAND_KIND = "citadel.command.v1"
_EVENT_KIND = "citadel.event.v1"
_SENSITIVE_FIELD_DENYLIST = {
    "audio_bytes",
    "pcm",
    "raw_pcm",
    "private_key",
    "password",
    "seed_phrase",
    "gps",
    "lat",
    "lon",
    "ip_address",
}


class ProtocolValidationError(ValueError):
    """Raised when command/event payloads violate schema or metadata policy."""


@dataclass(frozen=True)
class DaemonCommand:
    """Validated command envelope for Citadel daemon orchestration."""

    command: str
    request_id: str
    args: dict[str, Any] = field(default_factory=dict)
    capability_token: str | None = None

    def to_payload(self) -> dict[str, Any]:
        payload: dict[str, Any] = {
            "command": self.command,
            "request_id": self.request_id,
            "args": dict(self.args),
        }
        if self.capability_token is not None:
            payload["capability_token"] = self.capability_token
        return payload


@dataclass(frozen=True)
class DaemonEvent:
    """Normalized command result payload."""

    request_id: str
    status: str
    data: dict[str, Any]

    def to_payload(self) -> dict[str, Any]:
        return {"request_id": self.request_id, "status": self.status, "data": self.data}


def parse_command(payload: Mapping[str, Any]) -> DaemonCommand:
    """Validate and normalize inbound command payloads."""

    if not isinstance(payload, Mapping):
        raise ProtocolValidationError("command payload must be a mapping")

    _reject_unexpected_fields(payload, _ALLOWED_COMMAND_FIELDS, "command")

    command = payload.get("command")
    if not isinstance(command, str) or not command.strip():
        raise ProtocolValidationError("`command` must be a non-empty string")

    request_id = payload.get("request_id")
    if request_id is None:
        request_id = str(uuid4())
    if not isinstance(request_id, str) or not request_id.strip():
        raise ProtocolValidationError("`request_id` must be a non-empty string when provided")

    args = payload.get("args", {})
    if args is None:
        args = {}
    if not isinstance(args, Mapping):
        raise ProtocolValidationError("`args` must be an object/mapping")
    args = dict(args)
    _assert_json_safe(args, path="args")
    _assert_sensitive_field_policy(args, path="args")

    capability_token = payload.get("capability_token")
    if capability_token is not None:
        if not isinstance(capability_token, str) or not capability_token.strip():
            raise ProtocolValidationError(
                "`capability_token` must be a non-empty string when provided"
            )

    return DaemonCommand(
        command=command.strip(),
        request_id=request_id.strip(),
        args=args,
        capability_token=capability_token,
    )


def parse_event(payload: Mapping[str, Any]) -> DaemonEvent:
    if not isinstance(payload, Mapping):
        raise ProtocolValidationError("event payload must be a mapping")

    request_id = payload.get("request_id")
    status = payload.get("status")
    data = payload.get("data")

    if not isinstance(request_id, str) or not request_id.strip():
        raise ProtocolValidationError("event `request_id` must be a non-empty string")
    if not isinstance(status, str) or not status.strip():
        raise ProtocolValidationError("event `status` must be a non-empty string")
    if not isinstance(data, Mapping):
        raise ProtocolValidationError("event `data` must be an object/mapping")
    data = dict(data)
    _assert_json_safe(data, path="data")

    return DaemonEvent(request_id=request_id.strip(), status=status.strip(), data=data)


def build_success_event(request_id: str, data: Mapping[str, Any]) -> DaemonEvent:
    return DaemonEvent(request_id=request_id, status="ok", data=dict(data))


def encode_command_envelope(payload: Mapping[str, Any]) -> bytes:
    command = parse_command(payload)
    envelope = _COMMAND_ENVELOPE_PROTO()
    envelope.schema_version = _SCHEMA_VERSION
    envelope.kind = _COMMAND_KIND
    envelope.payload.command = command.command
    envelope.payload.request_id = command.request_id
    envelope.payload.args_json = _encode_json_mapping(command.args, path="args")
    if command.capability_token is not None:
        envelope.payload.capability_token = command.capability_token
    return envelope.SerializeToString()


def decode_command_envelope(wire_bytes: bytes | bytearray | memoryview) -> DaemonCommand:
    envelope = _decode_protobuf_envelope(
        wire_bytes=wire_bytes,
        envelope_class=_COMMAND_ENVELOPE_PROTO,
        expected_kind=_COMMAND_KIND,
    )
    payload = {
        "command": envelope.payload.command,
        "request_id": envelope.payload.request_id,
        "args": _decode_json_mapping(
            envelope.payload.args_json, field_name="args_json", path="args"
        ),
    }
    capability_token = envelope.payload.capability_token.strip()
    if capability_token:
        payload["capability_token"] = capability_token
    return parse_command(payload)


def encode_event_envelope(event: DaemonEvent) -> bytes:
    validated_event = parse_event(event.to_payload())
    envelope = _EVENT_ENVELOPE_PROTO()
    envelope.schema_version = _SCHEMA_VERSION
    envelope.kind = _EVENT_KIND
    envelope.payload.request_id = validated_event.request_id
    envelope.payload.status = validated_event.status
    envelope.payload.data_json = _encode_json_mapping(validated_event.data, path="data")
    return envelope.SerializeToString()


def decode_event_envelope(wire_bytes: bytes | bytearray | memoryview) -> DaemonEvent:
    envelope = _decode_protobuf_envelope(
        wire_bytes=wire_bytes,
        envelope_class=_EVENT_ENVELOPE_PROTO,
        expected_kind=_EVENT_KIND,
    )
    return parse_event(
        {
            "request_id": envelope.payload.request_id,
            "status": envelope.payload.status,
            "data": _decode_json_mapping(
                envelope.payload.data_json, field_name="data_json", path="data"
            ),
        }
    )


def _decode_protobuf_envelope(
    *,
    wire_bytes: bytes | bytearray | memoryview,
    envelope_class: type[Any],
    expected_kind: str,
) -> Any:
    if not isinstance(wire_bytes, (bytes, bytearray, memoryview)):
        raise ProtocolValidationError("wire payload must be bytes")

    envelope = envelope_class()
    try:
        envelope.ParseFromString(bytes(wire_bytes))
    except DecodeError as exc:
        raise ProtocolValidationError("wire payload is not valid protobuf envelope") from exc

    schema_version = int(envelope.schema_version)
    if schema_version != _SCHEMA_VERSION:
        raise ProtocolValidationError(
            f"unsupported envelope schema version: {schema_version!r}"
        )

    kind = envelope.kind.strip()
    if not kind:
        raise ProtocolValidationError("envelope `kind` must be a non-empty string")
    if kind != expected_kind:
        raise ProtocolValidationError(
            f"expected envelope kind `{expected_kind}`, got `{kind}`"
        )
    if not envelope.HasField("payload"):
        raise ProtocolValidationError("envelope missing `payload` field")

    return envelope


def _reject_unexpected_fields(
    payload: Mapping[str, Any], allowed_fields: set[str], label: str
) -> None:
    unexpected = set(payload.keys()) - allowed_fields
    if unexpected:
        keys = ", ".join(sorted(unexpected))
        raise ProtocolValidationError(f"unexpected {label} fields: {keys}")


def _encode_json_mapping(payload: Mapping[str, Any], path: str) -> str:
    _assert_json_safe(payload, path=path)
    return json.dumps(
        dict(payload), separators=(",", ":"), sort_keys=True, allow_nan=False
    )


def _decode_json_mapping(raw_json: str, *, field_name: str, path: str) -> dict[str, Any]:
    if not isinstance(raw_json, str):
        raise ProtocolValidationError(f"`{field_name}` must be a JSON string")
    if not raw_json.strip():
        return {}
    try:
        decoded = json.loads(raw_json)
    except json.JSONDecodeError as exc:
        raise ProtocolValidationError(f"`{field_name}` is not valid JSON") from exc
    if not isinstance(decoded, Mapping):
        raise ProtocolValidationError(f"`{field_name}` must decode to an object/mapping")
    decoded_map = dict(decoded)
    _assert_json_safe(decoded_map, path=path)
    return decoded_map


def _assert_json_safe(value: Any, path: str) -> None:
    if value is None or isinstance(value, (str, int, float, bool)):
        return
    if isinstance(value, (bytes, bytearray, memoryview)):
        raise ProtocolValidationError(
            f"{path} contains binary payload; media bytes must remain inside Rust core"
        )
    if isinstance(value, list):
        for idx, item in enumerate(value):
            _assert_json_safe(item, f"{path}[{idx}]")
        return
    if isinstance(value, Mapping):
        for key, item in value.items():
            if not isinstance(key, str):
                raise ProtocolValidationError(f"{path} contains non-string key")
            _assert_json_safe(item, f"{path}.{key}")
        return

    raise ProtocolValidationError(f"{path} contains unsupported type: {type(value).__name__}")


def _assert_sensitive_field_policy(value: Any, path: str) -> None:
    if isinstance(value, Mapping):
        for key, item in value.items():
            key_text = str(key).strip().lower()
            if key_text in _SENSITIVE_FIELD_DENYLIST:
                raise ProtocolValidationError(
                    f"{path}.{key} is denylisted for payload minimization policy"
                )
            _assert_sensitive_field_policy(item, f"{path}.{key_text}")
        return
    if isinstance(value, list):
        for idx, item in enumerate(value):
            _assert_sensitive_field_policy(item, f"{path}[{idx}]")


_COMMAND_ENVELOPE_PROTO = daemon_wire_pb2.CommandEnvelope
_EVENT_ENVELOPE_PROTO = daemon_wire_pb2.EventEnvelope
