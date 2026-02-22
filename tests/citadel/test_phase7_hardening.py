"""Phase 7 product-hardening unit tests."""

from __future__ import annotations

import hashlib
import tempfile
import unittest
import zipfile
from pathlib import Path

from citadel.daemon.anti_abuse import HandshakeThrottle, InviteEconomicsPolicy, mint_pow
from citadel.daemon.attachments import AttachmentProtocol, AttachmentProtocolError
from citadel.daemon.audio_commands import AudioCommandError, AudioCommandMapper
from citadel.daemon.contact_notes import ContactNotesVault
from citadel.daemon.hub_leasing import HubLeaseRegistry, HubLeasingError
from citadel.daemon.instance_lock import InstanceLock, InstanceLockError
from citadel.daemon.quarantine import QuarantineError, QuarantineVault


class AudioCommandMapperTests(unittest.TestCase):
    def test_audio_mapper_enforces_typed_payload_and_redaction(self) -> None:
        mapper = AudioCommandMapper()
        result = mapper.execute(
            "audio.devices.select",
            {"input_device_id": "input-default", "output_device_id": "output-headset"},
        )
        self.assertEqual(result.command, "audio.devices.select")
        self.assertTrue(str(result.state["active_input_device"]).startswith("id:"))
        self.assertTrue(str(result.state["active_output_device"]).startswith("id:"))

        with self.assertRaises(AudioCommandError):
            mapper.execute("audio.mute.set", {"raw_stats": "leak", "muted": True})


class AttachmentProtocolTests(unittest.TestCase):
    def test_transfer_requires_accept_and_verifies_integrity(self) -> None:
        protocol = AttachmentProtocol()
        payload = b"encrypted-bytes"
        digest = hashlib.sha256(payload).hexdigest()
        protocol.offer(
            attachment_id="att-1",
            file_name="safe.txt",
            media_class="text",
            size_bytes=len(payload),
            sha256=digest,
            encryption_header_b64="header",
        )
        with self.assertRaises(AttachmentProtocolError):
            protocol.transfer_chunk(
                attachment_id="att-1",
                chunk_index=0,
                ciphertext_chunk=payload,
            )

        protocol.accept(attachment_id="att-1", queue_without_download=False)
        protocol.transfer_chunk(
            attachment_id="att-1",
            chunk_index=0,
            ciphertext_chunk=payload,
        )
        receipt = protocol.finalize(attachment_id="att-1")
        self.assertEqual(receipt["sha256"], digest)


class QuarantineVaultTests(unittest.TestCase):
    def test_preview_is_memory_only_and_executable_is_metadata_only(self) -> None:
        vault = QuarantineVault()
        payload = b"MZ.....payload"
        digest = hashlib.sha256(payload).hexdigest()
        vault.offer(
            attachment_id="q-1",
            file_name="installer.exe",
            media_class="executable",
            expected_sha256=digest,
        )
        vault.accept(attachment_id="q-1")
        vault.transfer_ciphertext(attachment_id="q-1", ciphertext=payload)
        vault.verify(attachment_id="q-1")
        preview = vault.preview(attachment_id="q-1")
        self.assertEqual(preview["kind"], "metadata_only")
        self.assertTrue(preview["memory_only"])

    def test_zip_manifest_blocks_path_traversal(self) -> None:
        vault = QuarantineVault()
        with tempfile.TemporaryDirectory() as tmp_dir:
            archive_path = Path(tmp_dir) / "payload.zip"
            with zipfile.ZipFile(archive_path, "w") as archive:
                archive.writestr("../bad.txt", "x")
            ciphertext = archive_path.read_bytes()
        digest = hashlib.sha256(ciphertext).hexdigest()
        vault.offer(
            attachment_id="q-2",
            file_name="payload.zip",
            media_class="archive",
            expected_sha256=digest,
        )
        vault.accept(attachment_id="q-2")
        vault.transfer_ciphertext(attachment_id="q-2", ciphertext=ciphertext)
        vault.verify(attachment_id="q-2")
        with self.assertRaises(QuarantineError):
            vault.preview(attachment_id="q-2")


class ContactNotesVaultTests(unittest.TestCase):
    def test_sync_defaults_off_and_audit_redacted(self) -> None:
        vault = ContactNotesVault()
        note = vault.upsert_note(
            note_id="note-1",
            contact_id="contact-a",
            body_ciphertext="cipher-text",
        )
        self.assertEqual(note.note_id, "note-1")
        self.assertFalse(vault.is_sync_enabled(contact_id="contact-a"))
        audit = vault.audit_snapshot(limit=1)[0]
        self.assertTrue(str(audit["contact_ref"]).startswith("ref:"))
        self.assertNotIn("contact-a", str(audit))


class AntiAbusePolicyTests(unittest.TestCase):
    def test_invite_bruteforce_hits_lockout(self) -> None:
        policy = InviteEconomicsPolicy(
            default_ttl_seconds=120,
            max_verification_attempts=2,
            lockout_seconds=30,
        )
        for _ in range(2):
            failed = policy.verify(actor_id="actor-a", candidate_code="bad-code")
            self.assertFalse(failed["accepted"])
        locked = policy.verify(actor_id="actor-a", candidate_code="bad-code")
        self.assertEqual(locked["reason"], "invite_locked_out")

    def test_handshake_throttle_demands_pow_under_load(self) -> None:
        throttle = HandshakeThrottle(max_burst=10, burst_window_seconds=120, proof_difficulty=1)
        nonce = "nonce-a"
        weak = throttle.assess(actor_id="actor-b", proof_nonce=nonce, proof_hash="bad")
        self.assertFalse(weak["accepted"])

        # Find a nonce that meets difficulty=1.
        for idx in range(10_000):
            candidate_nonce = f"nonce-{idx}"
            digest = mint_pow("actor-b", candidate_nonce)
            if digest.startswith("0"):
                accepted = throttle.assess(
                    actor_id="actor-b",
                    proof_nonce=candidate_nonce,
                    proof_hash=digest,
                )
                self.assertTrue("proof_difficulty" in accepted)
                break
        else:
            self.fail("failed to find acceptable low-difficulty PoW sample")


class HubLeaseRegistryTests(unittest.TestCase):
    def test_hub_leases_enforce_exclusive_model_slot(self) -> None:
        leases = HubLeaseRegistry(max_ttl_seconds=120)
        first = leases.request(session_id="s1", model_id="stt", ttl_seconds=30)
        self.assertTrue(first.lease_id.startswith("hub-lease-"))
        with self.assertRaises(HubLeasingError):
            leases.request(session_id="s2", model_id="stt", ttl_seconds=30)
        leases.release(lease_id=first.lease_id, session_id="s1")
        second = leases.request(session_id="s2", model_id="stt", ttl_seconds=30)
        self.assertEqual(second.session_id, "s2")


class InstanceLockTests(unittest.TestCase):
    def test_second_lock_acquisition_fails_for_same_path(self) -> None:
        with tempfile.TemporaryDirectory() as tmp_dir:
            path = Path(tmp_dir) / "citadel.lock"
            first = InstanceLock(path)
            second = InstanceLock(path)
            first.acquire()
            try:
                with self.assertRaises(InstanceLockError):
                    second.acquire()
            finally:
                first.release()
                second.release()


if __name__ == "__main__":
    unittest.main()
