"""Single-command bridge for Citadel Flutter desktop adapter integration."""

from __future__ import annotations

import argparse
import json
import os
import queue
import sys
import threading
import time
from typing import Any, Mapping, TextIO

from citadel.daemon.main import CitadelDaemon, IpcSecurityContext
from citadel.daemon.rust_bridge import build_rust_security_bridge

_DEFAULT_UNLOCK_SECRET = "ui-unlock-secret-12345"
_DEFAULT_WATCHDOG_POLL_INTERVAL_SECS = 0.25
_DEFAULT_HEARTBEAT_TIMEOUT_SECS = 8.0


def execute_single_command(
    *,
    payload: Mapping[str, Any],
    unlock_secret: str = _DEFAULT_UNLOCK_SECRET,
    session_id: str = "ui-session",
    node_id: str = "ui-node",
    fingerprint: str = "trusted-fingerprint",
    transport: str = "named_pipe",
    peer_id: str = "local-process",
    sandbox_profile: str = "restricted",
) -> dict[str, Any]:
    runtime = _build_runtime(
        unlock_secret=unlock_secret,
        session_id=session_id,
        node_id=node_id,
        fingerprint=fingerprint,
        transport=transport,
        peer_id=peer_id,
        sandbox_profile=sandbox_profile,
    )
    try:
        return runtime.execute(payload=payload)
    finally:
        runtime.close()


class _DaemonBridgeRuntime:
    def __init__(
        self,
        *,
        daemon: CitadelDaemon,
        session_id: str,
        transport: str,
        peer_id: str,
        sandbox_profile: str,
    ) -> None:
        self._daemon = daemon
        self._session_id = session_id
        self._transport = transport
        self._peer_id = peer_id
        self._sandbox_profile = sandbox_profile

    def execute(self, *, payload: Mapping[str, Any]) -> dict[str, Any]:
        return self._daemon.execute_ws_command(
            session_id=self._session_id,
            payload=payload,
            ipc_context=IpcSecurityContext(
                transport=self._transport,
                peer_id=self._peer_id,
                sandbox_profile=self._sandbox_profile,
            ),
        )

    def close(self) -> None:
        self._daemon.stop()


def _build_runtime(
    *,
    unlock_secret: str,
    session_id: str,
    node_id: str,
    fingerprint: str,
    transport: str,
    peer_id: str,
    sandbox_profile: str,
) -> _DaemonBridgeRuntime:
    bridge = build_rust_security_bridge(
        allow_fallback=True,
        fallback_trusted_fingerprints={fingerprint},
    )
    daemon = CitadelDaemon(rust_bridge=bridge)
    daemon.start(unlock_secret=unlock_secret)
    daemon.register_session(
        session_id=session_id,
        node_id=node_id,
        fingerprint=fingerprint,
        ipc_context=IpcSecurityContext(
            transport=transport,
            peer_id=peer_id,
            sandbox_profile=sandbox_profile,
        ),
    )

    return _DaemonBridgeRuntime(
        daemon=daemon,
        session_id=session_id,
        transport=transport,
        peer_id=peer_id,
        sandbox_profile=sandbox_profile,
    )


def _serve_stream(
    *,
    runtime: _DaemonBridgeRuntime,
    input_stream: TextIO,
    output_stream: TextIO,
    parent_pid: int | None = None,
    heartbeat_timeout_secs: float | None = _DEFAULT_HEARTBEAT_TIMEOUT_SECS,
    watchdog_poll_interval_secs: float = _DEFAULT_WATCHDOG_POLL_INTERVAL_SECS,
) -> int:
    poll_interval = max(watchdog_poll_interval_secs, 0.1)
    heartbeat_timeout = (
        None
        if heartbeat_timeout_secs is None or heartbeat_timeout_secs <= 0
        else heartbeat_timeout_secs
    )
    last_heartbeat_at = time.monotonic()

    lines: queue.Queue[str | None] = queue.Queue()
    stop_event = threading.Event()

    def _reader() -> None:
        try:
            for raw_line in input_stream:
                if stop_event.is_set():
                    break
                lines.put(raw_line)
        finally:
            lines.put(None)

    reader = threading.Thread(
        target=_reader,
        name="citadel-ui-bridge-reader",
        daemon=True,
    )
    reader.start()

    try:
        while True:
            watchdog_reason = _watchdog_reason(
                parent_pid=parent_pid,
                heartbeat_timeout_secs=heartbeat_timeout,
                last_heartbeat_at=last_heartbeat_at,
            )
            if watchdog_reason is not None:
                output_stream.write(
                    json.dumps(
                        {
                            "request_id": "watchdog",
                            "status": "error",
                            "data": {"reason": watchdog_reason},
                        },
                        sort_keys=True,
                    )
                    + "\n"
                )
                output_stream.flush()
                return 0

            try:
                raw_line = lines.get(timeout=poll_interval)
            except queue.Empty:
                continue

            if raw_line is None:
                return 0

            line = raw_line.strip()
            if not line:
                continue

            request_id = "unknown"
            try:
                decoded = json.loads(line)
                if isinstance(decoded, Mapping):
                    request_id = str(decoded.get("request_id", request_id))
                    control = str(decoded.get("control", "")).strip().lower()
                    if control == "heartbeat":
                        last_heartbeat_at = time.monotonic()
                        output_stream.write(
                            json.dumps(
                                {
                                    "request_id": request_id,
                                    "status": "ok",
                                    "data": {"heartbeat": True},
                                },
                                sort_keys=True,
                            )
                            + "\n"
                        )
                        output_stream.flush()
                        continue
                    if control == "shutdown":
                        output_stream.write(
                            json.dumps(
                                {
                                    "request_id": request_id,
                                    "status": "ok",
                                    "data": {"shutdown": True},
                                },
                                sort_keys=True,
                            )
                            + "\n"
                        )
                        output_stream.flush()
                        return 0
                    event = runtime.execute(payload=decoded)
                    output_stream.write(json.dumps(event, sort_keys=True) + "\n")
                    output_stream.flush()
                    continue
                output_stream.write(
                    json.dumps(
                        {
                            "request_id": request_id,
                            "status": "error",
                            "data": {"reason": "payload_not_object"},
                        },
                        sort_keys=True,
                    )
                    + "\n"
                )
                output_stream.flush()
            except Exception as exc:  # pragma: no cover - stream guard path
                output_stream.write(
                    json.dumps(
                        {
                            "request_id": request_id,
                            "status": "error",
                            "data": {"reason": str(exc)},
                        },
                        sort_keys=True,
                    )
                    + "\n"
                )
                output_stream.flush()
    finally:
        stop_event.set()

    return 0


def _watchdog_reason(
    *,
    parent_pid: int | None,
    heartbeat_timeout_secs: float | None,
    last_heartbeat_at: float,
) -> str | None:
    if parent_pid is not None and parent_pid > 0 and not _is_pid_alive(parent_pid):
        return "parent_dead"
    if heartbeat_timeout_secs is not None:
        elapsed = time.monotonic() - last_heartbeat_at
        if elapsed > heartbeat_timeout_secs:
            return "heartbeat_timeout"
    return None


def _is_pid_alive(pid: int) -> bool:
    if pid <= 0:
        return True
    if sys.platform.startswith("win"):
        import ctypes

        PROCESS_QUERY_LIMITED_INFORMATION = 0x1000
        STILL_ACTIVE = 259
        kernel32 = ctypes.windll.kernel32
        handle = kernel32.OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION, False, pid)
        if handle == 0:
            return False
        try:
            code = ctypes.c_ulong()
            if kernel32.GetExitCodeProcess(handle, ctypes.byref(code)) == 0:
                return False
            return code.value == STILL_ACTIVE
        finally:
            kernel32.CloseHandle(handle)
    try:
        os.kill(pid, 0)
    except ProcessLookupError:
        return False
    except PermissionError:
        return True
    return True


def main() -> int:
    parser = argparse.ArgumentParser(description="Citadel Flutter UI command bridge")
    parser.add_argument("--payload-json", required=False, default=None)
    parser.add_argument("--unlock-secret", default=_DEFAULT_UNLOCK_SECRET)
    parser.add_argument("--session-id", default="ui-session")
    parser.add_argument("--node-id", default="ui-node")
    parser.add_argument("--fingerprint", default="trusted-fingerprint")
    parser.add_argument("--transport", default="named_pipe")
    parser.add_argument("--peer-id", default="local-process")
    parser.add_argument("--sandbox-profile", default="restricted")
    parser.add_argument("--parent-pid", type=int, default=None)
    parser.add_argument(
        "--heartbeat-timeout-secs",
        type=float,
        default=_DEFAULT_HEARTBEAT_TIMEOUT_SECS,
    )
    parser.add_argument(
        "--watchdog-poll-interval-secs",
        type=float,
        default=_DEFAULT_WATCHDOG_POLL_INTERVAL_SECS,
    )
    parser.add_argument("--stream", action="store_true")
    args = parser.parse_args()

    if args.stream:
        runtime = _build_runtime(
            unlock_secret=args.unlock_secret,
            session_id=args.session_id,
            node_id=args.node_id,
            fingerprint=args.fingerprint,
            transport=args.transport,
            peer_id=args.peer_id,
            sandbox_profile=args.sandbox_profile,
        )
        try:
            return _serve_stream(
                runtime=runtime,
                input_stream=sys.stdin,
                output_stream=sys.stdout,
                parent_pid=args.parent_pid,
                heartbeat_timeout_secs=args.heartbeat_timeout_secs,
                watchdog_poll_interval_secs=args.watchdog_poll_interval_secs,
            )
        finally:
            runtime.close()

    if args.payload_json is None:
        print(
            json.dumps(
                {
                    "request_id": "unknown",
                    "status": "error",
                    "data": {"reason": "payload_json_required_without_stream"},
                },
                sort_keys=True,
            )
        )
        return 0

    request_id = "unknown"
    try:
        payload = json.loads(args.payload_json)
        if isinstance(payload, Mapping):
            request_id = str(payload.get("request_id", request_id))
        result = execute_single_command(
            payload=payload,
            unlock_secret=args.unlock_secret,
            session_id=args.session_id,
            node_id=args.node_id,
            fingerprint=args.fingerprint,
            transport=args.transport,
            peer_id=args.peer_id,
            sandbox_profile=args.sandbox_profile,
        )
        print(json.dumps(result, sort_keys=True))
        return 0
    except Exception as exc:  # pragma: no cover - CLI guard path
        print(
            json.dumps(
                {
                    "request_id": request_id,
                    "status": "error",
                    "data": {"reason": str(exc)},
                },
                sort_keys=True,
            )
        )
        return 0


if __name__ == "__main__":
    raise SystemExit(main())
