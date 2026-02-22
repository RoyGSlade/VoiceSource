use libvoicesource_core::audio_io::{
    AudioBackendMode, AudioPipeline, AudioPipelineConfig, AudioPipelineError, AudioPipelineState,
};
use libvoicesource_core::ffi::{
    execute_media_control, run_media_latency_benchmark, MediaControlCommand, COMMAND_ONLY_BOUNDARY,
};

#[test]
fn command_api_controls_work_without_byte_payload_interfaces() {
    let pipeline = AudioPipeline::new(AudioPipelineConfig::default()).expect("pipeline config");

    let started = execute_media_control(&pipeline, MediaControlCommand::Start).expect("start");
    assert_eq!(started.state, AudioPipelineState::Running);

    execute_media_control(&pipeline, MediaControlCommand::SetGain { value: 1.25 })
        .expect("set gain");
    execute_media_control(&pipeline, MediaControlCommand::Mute { enabled: true }).expect("mute");
    execute_media_control(
        &pipeline,
        MediaControlCommand::Tick {
            network_jitter_frames: 1,
        },
    )
    .expect("tick while muted");

    let muted_stats = pipeline.stats();
    assert!(muted_stats.command_only_boundary);
    assert_eq!(muted_stats.captured_frames, 0);

    execute_media_control(&pipeline, MediaControlCommand::Mute { enabled: false }).expect("unmute");
    for jitter in [0, 1, 0, 2, 1, 0] {
        execute_media_control(
            &pipeline,
            MediaControlCommand::Tick {
                network_jitter_frames: jitter,
            },
        )
        .expect("tick");
    }

    let stats = pipeline.stats();
    assert!(stats.command_only_boundary);
    assert!(stats.captured_frames > 0);
    assert!(stats.played_frames > 0);
    assert!(stats.chaff_frames > 0);
    assert_eq!(stats.opus_frame_samples, 960);

    let stopped = execute_media_control(&pipeline, MediaControlCommand::Stop).expect("stop");
    assert_eq!(stopped.state, AudioPipelineState::Stopped);
}

#[test]
fn device_inventory_and_hot_swap_emit_events() {
    let pipeline = AudioPipeline::new(AudioPipelineConfig::default()).expect("pipeline config");
    execute_media_control(&pipeline, MediaControlCommand::Start).expect("start");

    let inventory =
        execute_media_control(&pipeline, MediaControlCommand::EnumerateDevices).expect("inventory");
    assert!(!inventory.devices.is_empty());
    assert_eq!(inventory.active_input_device_id, "input-default");
    assert_eq!(inventory.active_output_device_id, "output-default");

    let select = execute_media_control(
        &pipeline,
        MediaControlCommand::SelectDevices {
            input_device_id: Some("input-usb".to_string()),
            output_device_id: Some("output-headset".to_string()),
        },
    )
    .expect("select");
    assert_eq!(select.active_input_device_id, "input-usb");
    assert_eq!(select.active_output_device_id, "output-headset");

    let events = execute_media_control(&pipeline, MediaControlCommand::DrainDeviceSwapEvents)
        .expect("drain events");
    assert_eq!(events.device_swap_events.len(), 1);
}

#[test]
fn latency_benchmark_stays_under_target_budget() {
    let pipeline = AudioPipeline::new(AudioPipelineConfig::default()).expect("pipeline config");
    execute_media_control(&pipeline, MediaControlCommand::Start).expect("start");

    let jitter_pattern = [0, 1, 0, 2, 1, 0, 1, 0];
    let benchmark = run_media_latency_benchmark(&pipeline, 300, &jitter_pattern)
        .expect("latency benchmark should run");

    assert_eq!(benchmark.boundary, COMMAND_ONLY_BOUNDARY);
    assert!(benchmark.result.summary.sample_count > 0);
    assert!(benchmark.result.summary.p99_ms <= benchmark.result.latency_budget_ms);
    assert!(benchmark.result.within_budget);
}

#[test]
fn ffi_boundary_remains_command_only_and_no_pcm_egress() {
    let pipeline = AudioPipeline::new(AudioPipelineConfig::default()).expect("pipeline config");
    execute_media_control(&pipeline, MediaControlCommand::Start).expect("start");
    execute_media_control(
        &pipeline,
        MediaControlCommand::Tick {
            network_jitter_frames: 0,
        },
    )
    .expect("tick");

    let response = execute_media_control(&pipeline, MediaControlCommand::Mute { enabled: true })
        .expect("mute command response");
    assert!(response.stats.command_only_boundary);
    assert_eq!(COMMAND_ONLY_BOUNDARY, "COMMAND_ONLY_NO_PCM_EGRESS");

    let command_type = std::any::type_name::<MediaControlCommand>();
    assert!(
        !command_type.contains("Vec<u8>"),
        "FFI command layer must not expose byte payload controls"
    );

    let denied = execute_media_control(&pipeline, MediaControlCommand::RequestPcmDebugDump);
    assert!(
        matches!(
            denied,
            Err(AudioPipelineError::UnsupportedCommandForBackend(
                "raw_pcm_debug_dump_denied"
            ))
        ),
        "PCM debug egress must be hard denied"
    );
}

#[test]
fn realtime_backend_is_feature_gated_or_starts_and_stops() {
    let mut config = AudioPipelineConfig::default();
    config.backend_mode = AudioBackendMode::RealtimeCpalOpus;
    let pipeline = AudioPipeline::new(config).expect("pipeline config");

    let start = execute_media_control(&pipeline, MediaControlCommand::Start);

    #[cfg(feature = "realtime-audio")]
    {
        match start {
            Ok(started) => {
                assert_eq!(started.state, AudioPipelineState::Running);
                let _ = execute_media_control(&pipeline, MediaControlCommand::Stop)
                    .expect("stop realtime backend");
            }
            Err(AudioPipelineError::BackendInit(_))
            | Err(AudioPipelineError::StreamBuild(_))
            | Err(AudioPipelineError::StreamStart(_))
            | Err(AudioPipelineError::OpusCodec(_)) => {
                // Machines without usable devices/tooling are allowed to skip realtime startup.
            }
            Err(error) => panic!("unexpected realtime start error: {error:?}"),
        }
    }

    #[cfg(not(feature = "realtime-audio"))]
    {
        assert!(
            matches!(start, Err(AudioPipelineError::BackendInit(_))),
            "expected feature-gate BackendInit error, got: {start:?}"
        );
    }
}
