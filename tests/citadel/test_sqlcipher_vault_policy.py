"""Step 2.1 SQLCipher vault policy hardening tests."""

from __future__ import annotations

import unittest

from citadel.storage.sqlcipher.vault import SqlCipherVaultPolicy, VaultPolicyError


class SqlCipherVaultPolicyTests(unittest.TestCase):
    def test_validate_runtime_environment_rejects_forbidden_key_env(self) -> None:
        policy = SqlCipherVaultPolicy()
        with self.assertRaises(VaultPolicyError):
            policy.validate_runtime_environment(
                {"VOICESOURCE_SQLCIPHER_KEY": "inline-key-material"}
            )

    def test_unlock_rejects_path_and_env_like_reference_values(self) -> None:
        policy = SqlCipherVaultPolicy()
        with self.assertRaises(VaultPolicyError):
            policy.unlock("file:/tmp/secret.key")
        with self.assertRaises(VaultPolicyError):
            policy.unlock("env:SQLCIPHER_KEY")
        with self.assertRaises(VaultPolicyError):
            policy.unlock("C:\\secrets\\vault.key")

    def test_unlock_rejects_short_secret(self) -> None:
        policy = SqlCipherVaultPolicy(min_secret_length=12)
        with self.assertRaises(VaultPolicyError):
            policy.unlock("short-key")
        self.assertEqual(policy.unlock_attempt_count, 1)

    def test_unlock_and_lock_snapshot_has_no_secret_material(self) -> None:
        policy = SqlCipherVaultPolicy()
        policy.unlock("manual-interactive-secret-123")
        unlocked = policy.runtime_snapshot()
        self.assertTrue(unlocked["is_unlocked"])
        self.assertTrue(unlocked["has_key_fingerprint"])
        self.assertFalse(unlocked["key_on_disk_allowed"])
        self.assertEqual(unlocked["unlock_attempt_count"], 1)
        self.assertNotIn("manual-interactive-secret-123", repr(unlocked))

        policy.lock()
        locked = policy.runtime_snapshot()
        self.assertFalse(locked["is_unlocked"])
        self.assertFalse(locked["has_key_fingerprint"])


if __name__ == "__main__":
    unittest.main()
