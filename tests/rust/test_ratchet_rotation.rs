use libvoicesource_core::crypto_ratchet::RatchetState;

#[test]
fn rotation_enforces_default_interval_in_send_path() {
    let mut state = RatchetState::new([11u8; 32], [12u8; 32], [13u8; 32]);
    let mut epochs = Vec::new();

    for _ in 0..51 {
        let key = state.next_outbound_key().expect("next outbound key");
        epochs.push(key.epoch);
    }

    assert_eq!(epochs[0], 0);
    assert_eq!(epochs[49], 0);
    assert_eq!(epochs[50], 1);
    assert_eq!(state.rotations_applied(), 1);
    assert_eq!(state.rotation_interval(), 50);
}

#[test]
fn rotation_interval_is_bounded() {
    let low = RatchetState::new([1u8; 32], [2u8; 32], [3u8; 32]).with_rotation_interval(0);
    assert_eq!(low.rotation_interval(), 1);

    let high = RatchetState::new([1u8; 32], [2u8; 32], [3u8; 32]).with_rotation_interval(100_000);
    assert_eq!(high.rotation_interval(), 4096);
}

#[test]
fn rotation_keeps_message_numbers_monotonic() {
    let mut state =
        RatchetState::new([31u8; 32], [32u8; 32], [33u8; 32]).with_rotation_interval(25);

    for message_number in 0u64..80u64 {
        let key = state.next_outbound_key().expect("next outbound key");
        assert_eq!(key.message_number, message_number);
    }

    assert_eq!(state.rotations_applied(), 3);
    assert_eq!(state.next_rotation_message_number(), 100);
}
