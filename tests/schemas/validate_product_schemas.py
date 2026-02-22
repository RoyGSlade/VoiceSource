"""Phase 7.1 product-schema compatibility and sensitivity guardrails."""

from __future__ import annotations

import argparse
import json
import re
from dataclasses import dataclass
from pathlib import Path
from typing import Any

EXPECTED_PACKAGE = "voicesource.product.v1"

EXPECTED_MESSAGES = {
    "mic_control.proto": {
        "MicControlCommand",
        "MicControlEvent",
        "MicProfileSettings",
    },
    "rich_text.proto": {
        "RichTextDocument",
        "RichTextCommand",
        "TextStyleRun",
    },
    "attachments.proto": {
        "AttachmentOffer",
        "AttachmentAccept",
        "AttachmentProgress",
        "AttachmentReceipt",
    },
    "contact_notes.proto": {
        "ContactNoteRecord",
        "ContactNoteUpsert",
        "ContactNoteSyncPolicy",
    },
    "invites.proto": {
        "InviteCode",
        "InviteVerificationRequest",
        "InviteVerificationResult",
    },
    "hub_lease.proto": {
        "HubLeaseRequest",
        "HubLeaseGrant",
        "HubLeaseDeny",
        "HubLeaseRenew",
        "HubLeaseRelease",
    },
}

DENYLIST_FIELDS = {
    "audio_bytes",
    "pcm",
    "raw_pcm",
    "password",
    "private_key",
    "lat",
    "lon",
    "gps",
    "ip_address",
    "email",
    "phone_number",
}

MESSAGE_PATTERN = re.compile(r"^\s*message\s+([A-Za-z0-9_]+)\s*\{", re.MULTILINE)
FIELD_PATTERN = re.compile(
    r"^\s*(?:repeated\s+)?(?:[A-Za-z0-9_.]+)\s+([A-Za-z0-9_]+)\s*=\s*[0-9]+\s*;",
    re.MULTILINE,
)
PACKAGE_PATTERN = re.compile(r"^\s*package\s+([A-Za-z0-9_.]+)\s*;", re.MULTILINE)


@dataclass(frozen=True)
class SchemaIssue:
    file: str
    code: str
    detail: str

    def as_dict(self) -> dict[str, str]:
        return {"file": self.file, "code": self.code, "detail": self.detail}


def _read_proto(path: Path) -> str:
    return path.read_text(encoding="utf-8-sig")


def _extract_messages(content: str) -> set[str]:
    return {match.group(1) for match in MESSAGE_PATTERN.finditer(content)}


def _extract_fields(content: str) -> set[str]:
    return {match.group(1) for match in FIELD_PATTERN.finditer(content)}


def _extract_package(content: str) -> str:
    match = PACKAGE_PATTERN.search(content)
    if match is None:
        return ""
    return match.group(1).strip()


def _collect_issues(proto_root: Path) -> list[SchemaIssue]:
    issues: list[SchemaIssue] = []
    for file_name, expected_messages in EXPECTED_MESSAGES.items():
        path = proto_root / file_name
        if not path.exists():
            issues.append(
                SchemaIssue(
                    file=file_name,
                    code="missing_file",
                    detail="expected product schema file is missing",
                )
            )
            continue

        content = _read_proto(path)
        package_name = _extract_package(content)
        if package_name != EXPECTED_PACKAGE:
            issues.append(
                SchemaIssue(
                    file=file_name,
                    code="package_mismatch",
                    detail=f"expected package `{EXPECTED_PACKAGE}`, got `{package_name or 'none'}`",
                )
            )

        declared_messages = _extract_messages(content)
        missing_messages = sorted(expected_messages - declared_messages)
        for message_name in missing_messages:
            issues.append(
                SchemaIssue(
                    file=file_name,
                    code="missing_message",
                    detail=f"required message `{message_name}` not found",
                )
            )

        fields = {field.lower() for field in _extract_fields(content)}
        deny_hits = sorted(field for field in fields if field in DENYLIST_FIELDS)
        for deny_hit in deny_hits:
            issues.append(
                SchemaIssue(
                    file=file_name,
                    code="denylist_field",
                    detail=f"denylisted field `{deny_hit}` detected",
                )
            )

        if file_name == "attachments.proto":
            if "bytes preview" in content.lower() or "preview_bytes" in content.lower():
                issues.append(
                    SchemaIssue(
                        file=file_name,
                        code="offer_preview_leak",
                        detail="attachment schema must not include preview bytes in offer flow",
                    )
                )
        if file_name == "rich_text.proto":
            lower = content.lower()
            if "html" in lower or "markdown" in lower:
                issues.append(
                    SchemaIssue(
                        file=file_name,
                        code="unsafe_render_surface",
                        detail="rich text schema must stay typed-only and exclude html/markdown",
                    )
                )

    return issues


def evaluate_product_schema_contracts(proto_root: Path) -> dict[str, Any]:
    issues = _collect_issues(proto_root)
    return {
        "status": "pass" if not issues else "fail",
        "package": EXPECTED_PACKAGE,
        "checked_files": sorted(EXPECTED_MESSAGES.keys()),
        "issues": [issue.as_dict() for issue in issues],
    }


def _parse_args() -> argparse.Namespace:
    parser = argparse.ArgumentParser(description="Validate product schema contracts")
    parser.add_argument(
        "--proto-root",
        default="proto/product",
        help="Path to product proto directory",
    )
    parser.add_argument(
        "--output",
        default=None,
        help="Optional output JSON report path",
    )
    return parser.parse_args()


def main() -> int:
    args = _parse_args()
    proto_root = Path(args.proto_root).resolve()
    report = evaluate_product_schema_contracts(proto_root)
    payload = json.dumps(report, indent=2, sort_keys=True)
    if args.output:
        output_path = Path(args.output).resolve()
        output_path.parent.mkdir(parents=True, exist_ok=True)
        output_path.write_text(payload, encoding="utf-8")
        print(f"wrote product schema report: {output_path}")
    else:
        print(payload)
    return 0 if report["status"] == "pass" else 2


if __name__ == "__main__":
    raise SystemExit(main())
