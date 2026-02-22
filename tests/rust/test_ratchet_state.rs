use libvoicesource_core::crypto_ratchet::{RatchetError, RatchetState};
use libvoicesource_core::identity::{
    FingerprintVerificationMethod, IdentityKeyPair, IdentityTrustAssertion, IdentityTrustState,
};
use std::thread;
use std::time::Duration;

#[test]
fn identity_determinism_and_signature_stability() {
    let seed = [7u8; 32];
    let first = IdentityKeyPair::from_seed(seed);
    let second = IdentityKeyPair::from_seed(seed);
    let message = b"voicesource-step-1-2-identity";

    assert_eq!(first.public_key_bytes(), second.public_key_bytes());
    assert_eq!(first.public_key_hex(), second.public_key_hex());

    let first_signature = first.sign(message);
    let second_signature = second.sign(message);
    assert_eq!(first_signature, second_signature);

    let verified =
        IdentityKeyPair::verify_signature_bytes(first.public_key_bytes(), message, first_signature);
    assert!(verified.is_ok());

    let tampered = IdentityKeyPair::verify_signature_bytes(
        first.public_key_bytes(),
        b"tampered",
        first_signature,
    );
    assert!(tampered.is_err());
}

#[test]
fn ratchet_progression_and_replay_rejection() {
    let mut alice = RatchetState::new([1u8; 32], [2u8; 32], [3u8; 32]);
    let mut bob = RatchetState::new([1u8; 32], [3u8; 32], [2u8; 32]);

    let first_outbound = alice.next_outbound_key().expect("alice outbound 0");
    let first_inbound = bob
        .receive_inbound_key(first_outbound.message_number)
        .expect("bob inbound 0");
    assert_eq!(first_outbound.key, first_inbound.key);

    let replay = bob.receive_inbound_key(first_outbound.message_number);
    assert!(
        matches!(replay, Err(RatchetError::ReplayDetected(_))),
        "expected replay error, got: {replay:?}"
    );

    let second_outbound = alice.next_outbound_key().expect("alice outbound 1");
    let third_outbound = alice.next_outbound_key().expect("alice outbound 2");

    let third_inbound = bob
        .receive_inbound_key(third_outbound.message_number)
        .expect("bob inbound 2");
    assert_eq!(third_outbound.key, third_inbound.key);

    let delayed_second = bob
        .receive_inbound_key(second_outbound.message_number)
        .expect("bob delayed inbound 1");
    assert_eq!(second_outbound.key, delayed_second.key);
}

#[test]
fn recovery_after_compromise_rotates_state() {
    let mut compromised = RatchetState::new([11u8; 32], [12u8; 32], [13u8; 32]);
    let mut recovered = compromised.clone();

    let _ = compromised
        .next_outbound_key()
        .expect("compromised outbound baseline");
    recovered
        .recover_after_compromise([99u8; 32])
        .expect("recovery update");

    let compromised_next = compromised
        .next_outbound_key()
        .expect("compromised next key");
    let recovered_first = recovered.next_outbound_key().expect("recovered first key");

    assert_eq!(recovered_first.message_number, 0);
    assert_eq!(recovered.recovery_epoch(), 1);
    assert_ne!(compromised_next.key, recovered_first.key);
}

#[test]
fn identity_trust_flags_unverifiable_fingerprint_and_relay_drift() {
    let pair = IdentityKeyPair::from_seed([42u8; 32]);
    let mut blocked = IdentityTrustAssertion::new("node-alpha", pair.public_key());
    assert_eq!(blocked.trust_state(), IdentityTrustState::Unverified);

    blocked.verify_out_of_band("deadbeef", FingerprintVerificationMethod::ManualCompare);
    assert_eq!(blocked.trust_state(), IdentityTrustState::Blocked);

    let mut trusted = IdentityTrustAssertion::new("node-alpha", pair.public_key());
    let expected = trusted.expected_node_bound_fingerprint.clone();
    trusted.verify_out_of_band(&expected, FingerprintVerificationMethod::QrScan);
    assert_eq!(trusted.trust_state(), IdentityTrustState::Trusted);

    trusted.mark_relay_policy_violation();
    assert_eq!(trusted.trust_state(), IdentityTrustState::Blocked);
}

#[test]
fn network_change_resync_hint_tracks_step_1_1_hook_inputs() {
    let mut state = RatchetState::new([77u8; 32], [78u8; 32], [79u8; 32]);
    let hint = state.record_network_change_resync("node-zeta", 3);
    assert_eq!(hint.peer_node_id, "node-zeta");
    assert_eq!(hint.network_change_count, 3);

    let stored = state
        .last_resync_hint()
        .expect("stored resync hint should exist");
    assert_eq!(stored.peer_node_id, "node-zeta");
    assert_eq!(stored.network_change_count, 3);
}

#[test]
fn skipped_key_lifetime_expires_old_out_of_order_message() {
    let mut alice = RatchetState::new([21u8; 32], [22u8; 32], [23u8; 32]);
    let mut bob = RatchetState::new([21u8; 32], [23u8; 32], [22u8; 32])
        .with_skipped_key_lifetime(Duration::from_millis(5));

    let _first = alice.next_outbound_key().expect("alice outbound 0");
    let second = alice.next_outbound_key().expect("alice outbound 1");
    let third = alice.next_outbound_key().expect("alice outbound 2");

    let third_inbound = bob
        .receive_inbound_key(third.message_number)
        .expect("bob inbound 2");
    assert_eq!(third.key, third_inbound.key);
    assert_eq!(bob.skipped_key_count(), 2);

    thread::sleep(Duration::from_millis(10));
    let expired = bob.receive_inbound_key(second.message_number);
    assert!(
        matches!(expired, Err(RatchetError::ExpiredSkippedKey(_))),
        "expected ExpiredSkippedKey, got: {expired:?}"
    );
}

#[test]
fn skipped_key_cache_has_bounded_retention() {
    let mut alice = RatchetState::new([31u8; 32], [32u8; 32], [33u8; 32]);
    let mut bob = RatchetState::new([31u8; 32], [33u8; 32], [32u8; 32])
        .with_max_skip(8)
        .with_max_cached_skipped_keys(2);

    let first = alice.next_outbound_key().expect("alice outbound 0");
    let second = alice.next_outbound_key().expect("alice outbound 1");
    let third = alice.next_outbound_key().expect("alice outbound 2");
    let fourth = alice.next_outbound_key().expect("alice outbound 3");

    let fourth_inbound = bob
        .receive_inbound_key(fourth.message_number)
        .expect("bob inbound 3");
    assert_eq!(fourth.key, fourth_inbound.key);
    assert_eq!(bob.skipped_key_count(), 2);

    let oldest_evicted = bob.receive_inbound_key(first.message_number);
    assert!(
        matches!(oldest_evicted, Err(RatchetError::ReplayDetected(_))),
        "expected ReplayDetected for evicted key, got: {oldest_evicted:?}"
    );

    let second_inbound = bob
        .receive_inbound_key(second.message_number)
        .expect("bob inbound 1 should remain cached");
    assert_eq!(second.key, second_inbound.key);

    let third_inbound = bob
        .receive_inbound_key(third.message_number)
        .expect("bob inbound 2 should remain cached");
    assert_eq!(third.key, third_inbound.key);
}
