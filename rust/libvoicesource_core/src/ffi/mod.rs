//! Phase 1 Step 1.3: command-only media FFI surface with no PCM egress.

pub mod scout_bridge_contract;

use crate::audio_io::{
    AudioDeviceDescriptor, AudioDeviceSwapEvent, AudioLatencyBenchmark, AudioPipeline,
    AudioPipelineError, AudioPipelineState, AudioRuntimeStats,
};

pub const COMMAND_ONLY_BOUNDARY: &str = "COMMAND_ONLY_NO_PCM_EGRESS";

#[derive(Debug, Clone, PartialEq)]
pub enum MediaControlCommand {
    Start,
    Stop,
    Mute {
        enabled: bool,
    },
    SetGain {
        value: f32,
    },
    Tick {
        network_jitter_frames: u64,
    },
    EnumerateDevices,
    SelectDevices {
        input_device_id: Option<String>,
        output_device_id: Option<String>,
    },
    DrainDeviceSwapEvents,
    RequestPcmDebugDump,
}

#[derive(Debug, Clone, PartialEq)]
pub struct MediaControlResponse {
    pub state: AudioPipelineState,
    pub stats: AudioRuntimeStats,
    pub devices: Vec<AudioDeviceDescriptor>,
    pub active_input_device_id: String,
    pub active_output_device_id: String,
    pub device_swap_events: Vec<AudioDeviceSwapEvent>,
}

#[derive(Debug, Clone, PartialEq)]
pub struct MediaBenchmarkResponse {
    pub boundary: &'static str,
    pub result: AudioLatencyBenchmark,
}

pub fn execute_media_control(
    pipeline: &AudioPipeline,
    command: MediaControlCommand,
) -> Result<MediaControlResponse, AudioPipelineError> {
    let drain_device_events = matches!(command, MediaControlCommand::DrainDeviceSwapEvents);
    match &command {
        MediaControlCommand::Start => pipeline.start()?,
        MediaControlCommand::Stop => pipeline.stop()?,
        MediaControlCommand::Mute { enabled } => pipeline.set_mute(*enabled),
        MediaControlCommand::SetGain { value } => pipeline.set_gain(*value)?,
        MediaControlCommand::Tick {
            network_jitter_frames,
        } => pipeline.process_audio_tick(*network_jitter_frames)?,
        MediaControlCommand::EnumerateDevices => {}
        MediaControlCommand::SelectDevices {
            input_device_id,
            output_device_id,
        } => {
            let _ =
                pipeline.select_devices(input_device_id.as_deref(), output_device_id.as_deref())?;
        }
        MediaControlCommand::DrainDeviceSwapEvents => {}
        MediaControlCommand::RequestPcmDebugDump => {
            return Err(AudioPipelineError::UnsupportedCommandForBackend(
                "raw_pcm_debug_dump_denied",
            ))
        }
    }

    let stats = pipeline.stats();
    let (active_input_device_id, active_output_device_id) = pipeline.active_device_ids();
    let devices = pipeline.list_devices();
    let device_swap_events = if drain_device_events {
        pipeline.drain_device_swap_events()
    } else {
        Vec::new()
    };
    Ok(MediaControlResponse {
        state: stats.state,
        stats,
        devices,
        active_input_device_id,
        active_output_device_id,
        device_swap_events,
    })
}

pub fn run_media_latency_benchmark(
    pipeline: &AudioPipeline,
    iterations: usize,
    jitter_pattern: &[u64],
) -> Result<MediaBenchmarkResponse, AudioPipelineError> {
    let result = pipeline.run_latency_benchmark(iterations, jitter_pattern)?;
    Ok(MediaBenchmarkResponse {
        boundary: COMMAND_ONLY_BOUNDARY,
        result,
    })
}
