"""SQLCipher unlock policy scaffolding for Citadel daemon security gates."""

from __future__ import annotations

import hashlib
import os
import re
from collections.abc import Mapping

_DEFAULT_FORBIDDEN_KEY_ENV_VARS = frozenset(
    {
        "VOICESOURCE_SQLCIPHER_KEY",
        "VOICESOURCE_VAULT_KEY",
        "SQLCIPHER_KEY",
        "CITADEL_VAULT_KEY",
    }
)
_WINDOWS_DRIVE_PATH_PATTERN = re.compile(r"^[a-zA-Z]:[\\/]")


class VaultPolicyError(ValueError):
    """Raised when unlock material violates policy."""


class SqlCipherVaultPolicy:
    """Interactive unlock/no-key-on-disk policy model."""

    def __init__(
        self,
        *,
        min_secret_length: int = 12,
        forbidden_key_env_vars: frozenset[str] | None = None,
    ) -> None:
        self._min_secret_length = min_secret_length
        self._forbidden_key_env_vars = (
            forbidden_key_env_vars or _DEFAULT_FORBIDDEN_KEY_ENV_VARS
        )
        self._key_fingerprint: str | None = None
        self._is_unlocked = False
        self._unlock_attempt_count = 0

    @property
    def is_unlocked(self) -> bool:
        return self._is_unlocked

    @property
    def key_on_disk_allowed(self) -> bool:
        return False

    @property
    def unlock_attempt_count(self) -> int:
        return self._unlock_attempt_count

    def runtime_snapshot(self) -> dict[str, object]:
        return {
            "is_unlocked": self._is_unlocked,
            "unlock_attempt_count": self._unlock_attempt_count,
            "key_on_disk_allowed": self.key_on_disk_allowed,
            "has_key_fingerprint": self._key_fingerprint is not None,
        }

    def validate_runtime_environment(
        self, environment: Mapping[str, str] | None = None
    ) -> None:
        env = environment if environment is not None else os.environ
        normalized = {str(key).upper(): str(value) for key, value in env.items()}
        for key in self._forbidden_key_env_vars:
            value = normalized.get(key.upper(), "")
            if value.strip():
                raise VaultPolicyError(
                    f"unlock secret must not be sourced from environment variable `{key}`"
                )

    def unlock(
        self, interactive_secret: str, *, environment: Mapping[str, str] | None = None
    ) -> None:
        self._unlock_attempt_count += 1
        self.validate_runtime_environment(environment)
        if not isinstance(interactive_secret, str) or not interactive_secret.strip():
            raise VaultPolicyError("interactive unlock secret must be a non-empty string")

        normalized = interactive_secret.strip()
        if len(normalized) < self._min_secret_length:
            raise VaultPolicyError(
                f"interactive unlock secret must be at least {self._min_secret_length} characters"
            )

        # Reject path-like/environment-like references to reduce key-material leakage.
        lowered = normalized.lower()
        if lowered.startswith(("file:", "./", "../", "~/", "env:", "$", "${")):
            raise VaultPolicyError(
                "unlock secret must not reference on-disk or environment key material"
            )
        if normalized.startswith(("\\\\", "\\", "/")) or _WINDOWS_DRIVE_PATH_PATTERN.match(
            normalized
        ):
            raise VaultPolicyError("unlock secret must not reference on-disk key material")

        self._key_fingerprint = hashlib.blake2s(
            normalized.encode("utf-8"), digest_size=16
        ).hexdigest()
        self._is_unlocked = True

    def lock(self) -> None:
        self._key_fingerprint = None
        self._is_unlocked = False
