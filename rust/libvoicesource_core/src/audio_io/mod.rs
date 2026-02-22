//! Phase 1 Step 1.3: command-only audio pipeline with simulated and realtime backends.

use crate::audio_codec::{
    summarize_latency_ms, EncodedFrame, FrameKind, JitterBuffer, JitterBufferConfig,
    LatencySummary, FRAME_DURATION_MS, NORMALIZED_PAYLOAD_BYTES, OPUS_FRAME_SAMPLES_48K_20MS,
};
use crate::chaff::{ChaffProfile, ChaffScheduler};
use std::mem;
use std::sync::Mutex;
use thiserror::Error;

#[cfg(feature = "realtime-audio")]
mod realtime;

#[cfg(feature = "realtime-audio")]
use realtime::{start_realtime_runtime, RealtimeRuntime};

#[cfg(not(feature = "realtime-audio"))]
struct RealtimeRuntime;

#[cfg(not(feature = "realtime-audio"))]
impl RealtimeRuntime {
    fn snapshot(&self) -> RealtimeSnapshot {
        RealtimeSnapshot::default()
    }

    fn set_mute(&self, _muted: bool) {}

    fn set_gain(&self, _gain: f32) {}
}

#[cfg(not(feature = "realtime-audio"))]
fn start_realtime_runtime(
    _config: &AudioPipelineConfig,
    _initial_mute: bool,
    _initial_gain: f32,
) -> Result<RealtimeRuntime, AudioPipelineError> {
    Err(AudioPipelineError::BackendInit(
        "realtime audio backend is disabled; rebuild with `--features realtime-audio` and install CMake"
            .to_string(),
    ))
}

#[derive(Debug, Clone, Default)]
pub(crate) struct RealtimeSnapshot {
    pub captured_frames: u64,
    pub played_frames: u64,
    pub dropped_frames: u64,
    pub chaff_frames: u64,
    pub latency_samples_ms: Vec<f32>,
    pub opus_frame_samples: usize,
}

#[derive(Debug, Error, Clone, PartialEq)]
pub enum AudioPipelineError {
    #[error("audio pipeline already running")]
    AlreadyRunning,
    #[error("audio pipeline is not running")]
    NotRunning,
    #[error("gain out of range: {0}")]
    InvalidGain(f32),
    #[error("invalid latency budget: {0}")]
    InvalidLatencyBudget(f32),
    #[error("media command `{0}` is not supported by the active backend")]
    UnsupportedCommandForBackend(&'static str),
    #[error("audio backend initialization failed: {0}")]
    BackendInit(String),
    #[error("audio stream build failed: {0}")]
    StreamBuild(String),
    #[error("audio stream start failed: {0}")]
    StreamStart(String),
    #[error("opus codec error: {0}")]
    OpusCodec(String),
    #[error("unknown {kind} device id `{device_id}`")]
    UnknownDevice {
        kind: &'static str,
        device_id: String,
    },
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum AudioDeviceKind {
    Input,
    Output,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct AudioDeviceDescriptor {
    pub device_id: String,
    pub kind: AudioDeviceKind,
    pub default_device: bool,
    pub redacted_label: String,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct AudioDeviceSwapEvent {
    pub tick: u64,
    pub previous_input_device_id: String,
    pub active_input_device_id: String,
    pub previous_output_device_id: String,
    pub active_output_device_id: String,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum AudioPipelineState {
    Stopped,
    Running,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum AudioBackendMode {
    Simulated,
    RealtimeCpalOpus,
}

impl Default for AudioBackendMode {
    fn default() -> Self {
        Self::Simulated
    }
}

#[derive(Debug, Clone, PartialEq)]
pub struct AudioPipelineConfig {
    pub frame_duration_ms: u64,
    pub latency_budget_ms: f32,
    pub jitter_buffer: JitterBufferConfig,
    pub chaff_profile: ChaffProfile,
    pub backend_mode: AudioBackendMode,
}

impl Default for AudioPipelineConfig {
    fn default() -> Self {
        Self {
            frame_duration_ms: FRAME_DURATION_MS,
            latency_budget_ms: 120.0,
            jitter_buffer: JitterBufferConfig::default(),
            chaff_profile: ChaffProfile::default(),
            backend_mode: AudioBackendMode::Simulated,
        }
    }
}

#[derive(Debug, Clone, PartialEq)]
pub struct AudioRuntimeStats {
    pub state: AudioPipelineState,
    pub muted: bool,
    pub gain: f32,
    pub captured_frames: u64,
    pub played_frames: u64,
    pub dropped_frames: u64,
    pub chaff_frames: u64,
    pub latency: LatencySummary,
    pub latency_budget_ms: f32,
    pub command_only_boundary: bool,
    pub opus_frame_samples: usize,
}

#[derive(Debug, Clone, PartialEq)]
pub struct AudioLatencyBenchmark {
    pub iterations: usize,
    pub summary: LatencySummary,
    pub latency_budget_ms: f32,
    pub within_budget: bool,
}

#[derive(Debug, Clone, PartialEq, Eq)]
struct InTransitFrame {
    arrival_tick: u64,
    frame: EncodedFrame,
}

struct AudioPipelineInner {
    state: AudioPipelineState,
    muted: bool,
    gain: f32,
    tick: u64,
    next_sequence: u64,
    captured_frames: u64,
    played_frames: u64,
    dropped_frames: u64,
    chaff_frames: u64,
    jitter_drops_observed: u64,
    latency_samples_ms: Vec<f32>,
    jitter_buffer: JitterBuffer,
    in_transit: Vec<InTransitFrame>,
    chaff_scheduler: ChaffScheduler,
    realtime_runtime: Option<RealtimeRuntime>,
    input_devices: Vec<AudioDeviceDescriptor>,
    output_devices: Vec<AudioDeviceDescriptor>,
    active_input_device_id: String,
    active_output_device_id: String,
    device_swap_events: Vec<AudioDeviceSwapEvent>,
}

impl AudioPipelineInner {
    fn new(config: &AudioPipelineConfig) -> Self {
        let (input_devices, output_devices) = default_device_inventory();
        let active_input_device_id = input_devices
            .iter()
            .find(|device| device.default_device)
            .or_else(|| input_devices.first())
            .map(|device| device.device_id.clone())
            .unwrap_or_else(|| "input-default".to_string());
        let active_output_device_id = output_devices
            .iter()
            .find(|device| device.default_device)
            .or_else(|| output_devices.first())
            .map(|device| device.device_id.clone())
            .unwrap_or_else(|| "output-default".to_string());
        Self {
            state: AudioPipelineState::Stopped,
            muted: false,
            gain: 1.0,
            tick: 0,
            next_sequence: 0,
            captured_frames: 0,
            played_frames: 0,
            dropped_frames: 0,
            chaff_frames: 0,
            jitter_drops_observed: 0,
            latency_samples_ms: Vec::new(),
            jitter_buffer: JitterBuffer::new(config.jitter_buffer),
            in_transit: Vec::new(),
            chaff_scheduler: ChaffScheduler::new(config.chaff_profile),
            realtime_runtime: None,
            input_devices,
            output_devices,
            active_input_device_id,
            active_output_device_id,
            device_swap_events: Vec::new(),
        }
    }
}

pub struct AudioPipeline {
    config: AudioPipelineConfig,
    inner: Mutex<AudioPipelineInner>,
}

impl AudioPipeline {
    pub fn new(config: AudioPipelineConfig) -> Result<Self, AudioPipelineError> {
        if !config.latency_budget_ms.is_finite() || config.latency_budget_ms <= 0.0 {
            return Err(AudioPipelineError::InvalidLatencyBudget(
                config.latency_budget_ms,
            ));
        }
        if config.chaff_profile.normalized_payload_bytes == 0 {
            return Err(AudioPipelineError::BackendInit(
                "normalized payload bytes must be greater than zero".to_string(),
            ));
        }

        Ok(Self {
            inner: Mutex::new(AudioPipelineInner::new(&config)),
            config,
        })
    }

    pub fn start(&self) -> Result<(), AudioPipelineError> {
        let mut inner = self.inner.lock().expect("audio mutex poisoned");
        if inner.state == AudioPipelineState::Running {
            return Err(AudioPipelineError::AlreadyRunning);
        }

        if matches!(self.config.backend_mode, AudioBackendMode::RealtimeCpalOpus) {
            let runtime = start_realtime_runtime(&self.config, inner.muted, inner.gain)?;
            inner.realtime_runtime = Some(runtime);
        }

        inner.state = AudioPipelineState::Running;
        Ok(())
    }

    pub fn stop(&self) -> Result<(), AudioPipelineError> {
        let mut inner = self.inner.lock().expect("audio mutex poisoned");
        if inner.state == AudioPipelineState::Stopped {
            return Err(AudioPipelineError::NotRunning);
        }

        if let Some(runtime) = inner.realtime_runtime.take() {
            let snapshot = runtime.snapshot();
            inner.captured_frames = inner
                .captured_frames
                .saturating_add(snapshot.captured_frames);
            inner.played_frames = inner.played_frames.saturating_add(snapshot.played_frames);
            inner.dropped_frames = inner.dropped_frames.saturating_add(snapshot.dropped_frames);
            inner.chaff_frames = inner.chaff_frames.saturating_add(snapshot.chaff_frames);
            inner
                .latency_samples_ms
                .extend(snapshot.latency_samples_ms.into_iter());
        }

        inner.state = AudioPipelineState::Stopped;
        inner.tick = 0;
        inner.next_sequence = 0;
        inner.in_transit.clear();
        inner.jitter_buffer.reset();
        inner.jitter_drops_observed = 0;
        Ok(())
    }

    pub fn set_mute(&self, muted: bool) {
        let mut inner = self.inner.lock().expect("audio mutex poisoned");
        inner.muted = muted;
        if let Some(runtime) = inner.realtime_runtime.as_ref() {
            runtime.set_mute(muted);
        }
    }

    pub fn set_gain(&self, gain: f32) -> Result<(), AudioPipelineError> {
        if !gain.is_finite() || !(0.0..=4.0).contains(&gain) {
            return Err(AudioPipelineError::InvalidGain(gain));
        }
        let mut inner = self.inner.lock().expect("audio mutex poisoned");
        inner.gain = gain;
        if let Some(runtime) = inner.realtime_runtime.as_ref() {
            runtime.set_gain(gain);
        }
        Ok(())
    }

    pub fn process_audio_tick(&self, network_jitter_frames: u64) -> Result<(), AudioPipelineError> {
        let mut inner = self.inner.lock().expect("audio mutex poisoned");
        if inner.state != AudioPipelineState::Running {
            return Err(AudioPipelineError::NotRunning);
        }
        if inner.realtime_runtime.is_some() {
            return Err(AudioPipelineError::UnsupportedCommandForBackend("Tick"));
        }

        inner.tick = inner.tick.saturating_add(1);
        let tick = inner.tick;
        flush_arrivals(&mut inner);

        let emitted_voice = !inner.muted;
        if emitted_voice {
            let frame = EncodedFrame {
                sequence: inner.next_sequence,
                capture_tick: tick,
                kind: FrameKind::Voice,
                normalized_payload_bytes: NORMALIZED_PAYLOAD_BYTES,
            };
            inner.next_sequence = inner.next_sequence.saturating_add(1);
            inner.captured_frames = inner.captured_frames.saturating_add(1);
            inner.in_transit.push(InTransitFrame {
                arrival_tick: tick.saturating_add(network_jitter_frames),
                frame,
            });
        }

        if !emitted_voice && inner.chaff_scheduler.should_emit(tick) {
            let chaff_size = inner.chaff_scheduler.profile().normalized_payload_bytes;
            let frame = EncodedFrame {
                sequence: inner.next_sequence,
                capture_tick: tick,
                kind: FrameKind::Chaff,
                normalized_payload_bytes: chaff_size,
            };
            inner.next_sequence = inner.next_sequence.saturating_add(1);
            inner.chaff_frames = inner.chaff_frames.saturating_add(1);
            inner.in_transit.push(InTransitFrame {
                arrival_tick: tick,
                frame,
            });
        }

        flush_arrivals(&mut inner);

        if let Some(frame) = inner.jitter_buffer.pop_for_playout() {
            inner.played_frames = inner.played_frames.saturating_add(1);
            if frame.kind == FrameKind::Voice {
                let latency_ticks = inner.tick.saturating_sub(frame.capture_tick);
                let latency_ms = latency_ticks as f32 * self.config.frame_duration_ms as f32;
                inner.latency_samples_ms.push(latency_ms);
            }
        }

        let total_jitter_drops = inner.jitter_buffer.dropped_frames();
        if total_jitter_drops > inner.jitter_drops_observed {
            inner.dropped_frames = inner
                .dropped_frames
                .saturating_add(total_jitter_drops - inner.jitter_drops_observed);
            inner.jitter_drops_observed = total_jitter_drops;
        }

        Ok(())
    }

    pub fn run_latency_benchmark(
        &self,
        iterations: usize,
        jitter_pattern: &[u64],
    ) -> Result<AudioLatencyBenchmark, AudioPipelineError> {
        {
            let inner = self.inner.lock().expect("audio mutex poisoned");
            if inner.realtime_runtime.is_some() {
                return Err(AudioPipelineError::UnsupportedCommandForBackend(
                    "run_latency_benchmark",
                ));
            }
        }

        for idx in 0..iterations {
            let jitter = if jitter_pattern.is_empty() {
                0
            } else {
                jitter_pattern[idx % jitter_pattern.len()]
            };
            self.process_audio_tick(jitter)?;
        }

        let stats = self.stats();
        Ok(AudioLatencyBenchmark {
            iterations,
            within_budget: stats.latency.p99_ms <= self.config.latency_budget_ms,
            summary: stats.latency,
            latency_budget_ms: self.config.latency_budget_ms,
        })
    }

    pub fn stats(&self) -> AudioRuntimeStats {
        let inner = self.inner.lock().expect("audio mutex poisoned");
        let mut captured_frames = inner.captured_frames;
        let mut played_frames = inner.played_frames;
        let mut dropped_frames = inner.dropped_frames;
        let mut chaff_frames = inner.chaff_frames;
        let mut latency_samples = inner.latency_samples_ms.clone();
        let mut opus_frame_samples = OPUS_FRAME_SAMPLES_48K_20MS;

        if let Some(runtime) = inner.realtime_runtime.as_ref() {
            let snapshot = runtime.snapshot();
            captured_frames = captured_frames.saturating_add(snapshot.captured_frames);
            played_frames = played_frames.saturating_add(snapshot.played_frames);
            dropped_frames = dropped_frames.saturating_add(snapshot.dropped_frames);
            chaff_frames = chaff_frames.saturating_add(snapshot.chaff_frames);
            latency_samples.extend(snapshot.latency_samples_ms);
            if snapshot.opus_frame_samples > 0 {
                opus_frame_samples = snapshot.opus_frame_samples;
            }
        }

        AudioRuntimeStats {
            state: inner.state,
            muted: inner.muted,
            gain: inner.gain,
            captured_frames,
            played_frames,
            dropped_frames,
            chaff_frames,
            latency: summarize_latency_ms(&latency_samples),
            latency_budget_ms: self.config.latency_budget_ms,
            command_only_boundary: true,
            opus_frame_samples,
        }
    }

    pub fn list_devices(&self) -> Vec<AudioDeviceDescriptor> {
        let inner = self.inner.lock().expect("audio mutex poisoned");
        inner
            .input_devices
            .iter()
            .chain(inner.output_devices.iter())
            .cloned()
            .collect()
    }

    pub fn active_device_ids(&self) -> (String, String) {
        let inner = self.inner.lock().expect("audio mutex poisoned");
        (
            inner.active_input_device_id.clone(),
            inner.active_output_device_id.clone(),
        )
    }

    pub fn select_devices(
        &self,
        input_device_id: Option<&str>,
        output_device_id: Option<&str>,
    ) -> Result<AudioDeviceSwapEvent, AudioPipelineError> {
        let mut inner = self.inner.lock().expect("audio mutex poisoned");
        let next_input_id = input_device_id
            .map(|value| value.trim().to_string())
            .unwrap_or_else(|| inner.active_input_device_id.clone());
        let next_output_id = output_device_id
            .map(|value| value.trim().to_string())
            .unwrap_or_else(|| inner.active_output_device_id.clone());

        if !inner
            .input_devices
            .iter()
            .any(|device| device.device_id == next_input_id)
        {
            return Err(AudioPipelineError::UnknownDevice {
                kind: "input",
                device_id: next_input_id,
            });
        }
        if !inner
            .output_devices
            .iter()
            .any(|device| device.device_id == next_output_id)
        {
            return Err(AudioPipelineError::UnknownDevice {
                kind: "output",
                device_id: next_output_id,
            });
        }

        let event = AudioDeviceSwapEvent {
            tick: inner.tick,
            previous_input_device_id: inner.active_input_device_id.clone(),
            active_input_device_id: next_input_id,
            previous_output_device_id: inner.active_output_device_id.clone(),
            active_output_device_id: next_output_id,
        };
        inner.active_input_device_id = event.active_input_device_id.clone();
        inner.active_output_device_id = event.active_output_device_id.clone();
        inner.device_swap_events.push(event.clone());
        if inner.device_swap_events.len() > 64 {
            let keep_from = inner.device_swap_events.len().saturating_sub(64);
            inner.device_swap_events = inner.device_swap_events.split_off(keep_from);
        }
        Ok(event)
    }

    pub fn drain_device_swap_events(&self) -> Vec<AudioDeviceSwapEvent> {
        let mut inner = self.inner.lock().expect("audio mutex poisoned");
        mem::take(&mut inner.device_swap_events)
    }
}

fn flush_arrivals(inner: &mut AudioPipelineInner) {
    let now = inner.tick;
    let mut still_in_transit = Vec::new();
    for transit in mem::take(&mut inner.in_transit) {
        if transit.arrival_tick <= now {
            inner.jitter_buffer.push(transit.frame);
        } else {
            still_in_transit.push(transit);
        }
    }
    inner.in_transit = still_in_transit;
}

fn default_device_inventory() -> (Vec<AudioDeviceDescriptor>, Vec<AudioDeviceDescriptor>) {
    let input_devices = vec![
        AudioDeviceDescriptor {
            device_id: "input-default".to_string(),
            kind: AudioDeviceKind::Input,
            default_device: true,
            redacted_label: "input-device-a".to_string(),
        },
        AudioDeviceDescriptor {
            device_id: "input-usb".to_string(),
            kind: AudioDeviceKind::Input,
            default_device: false,
            redacted_label: "input-device-b".to_string(),
        },
    ];
    let output_devices = vec![
        AudioDeviceDescriptor {
            device_id: "output-default".to_string(),
            kind: AudioDeviceKind::Output,
            default_device: true,
            redacted_label: "output-device-a".to_string(),
        },
        AudioDeviceDescriptor {
            device_id: "output-headset".to_string(),
            kind: AudioDeviceKind::Output,
            default_device: false,
            redacted_label: "output-device-b".to_string(),
        },
    ];
    (input_devices, output_devices)
}
