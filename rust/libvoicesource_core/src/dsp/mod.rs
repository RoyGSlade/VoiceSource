//! Phase 7: deterministic DSP chain (HPF/DC removal -> NS -> AGC -> AEC -> VAD gate).

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum DspStage {
    HighPassDcRemoval,
    NoiseSuppression,
    AutomaticGainControl,
    AcousticEchoCancellation,
    VadGate,
}

pub const FIXED_DSP_ORDER: [DspStage; 5] = [
    DspStage::HighPassDcRemoval,
    DspStage::NoiseSuppression,
    DspStage::AutomaticGainControl,
    DspStage::AcousticEchoCancellation,
    DspStage::VadGate,
];

#[derive(Debug, Clone, Copy, PartialEq)]
pub struct DspConfig {
    pub high_pass_alpha: f32,
    pub noise_floor: f32,
    pub agc_target_rms: f32,
    pub agc_max_gain: f32,
    pub aec_reference_mix: f32,
    pub vad_threshold: f32,
}

impl Default for DspConfig {
    fn default() -> Self {
        Self {
            high_pass_alpha: 0.975,
            noise_floor: 0.012,
            agc_target_rms: 0.18,
            agc_max_gain: 8.0,
            aec_reference_mix: 0.22,
            vad_threshold: 0.015,
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq)]
pub struct DspFrameStats {
    pub input_rms: f32,
    pub output_rms: f32,
    pub voice_detected: bool,
}

#[derive(Debug, Clone, PartialEq)]
pub struct DspChain {
    config: DspConfig,
}

impl DspChain {
    pub fn new(config: DspConfig) -> Self {
        Self { config }
    }

    pub fn config(&self) -> DspConfig {
        self.config
    }

    pub fn stage_order(&self) -> &'static [DspStage] {
        &FIXED_DSP_ORDER
    }

    pub fn process_frame(&self, frame: &[f32], reference: &[f32]) -> (Vec<f32>, DspFrameStats) {
        if frame.is_empty() {
            return (
                Vec::new(),
                DspFrameStats {
                    input_rms: 0.0,
                    output_rms: 0.0,
                    voice_detected: false,
                },
            );
        }

        let input_rms = rms(frame);
        let mut current = high_pass_dc_remove(frame, self.config.high_pass_alpha);
        noise_suppress(&mut current, self.config.noise_floor);
        apply_agc(
            &mut current,
            self.config.agc_target_rms,
            self.config.agc_max_gain,
        );
        apply_aec(&mut current, reference, self.config.aec_reference_mix);
        let voice_detected = apply_vad_gate(&mut current, self.config.vad_threshold);
        let output_rms = rms(&current);

        (
            current,
            DspFrameStats {
                input_rms,
                output_rms,
                voice_detected,
            },
        )
    }
}

fn high_pass_dc_remove(frame: &[f32], alpha: f32) -> Vec<f32> {
    let mut output = Vec::with_capacity(frame.len());
    let mut previous_input = 0.0f32;
    let mut previous_output = 0.0f32;
    for &sample in frame {
        let hp = alpha.mul_add(previous_output + sample - previous_input, 0.0);
        output.push(hp.clamp(-1.0, 1.0));
        previous_input = sample;
        previous_output = hp;
    }
    output
}

fn noise_suppress(samples: &mut [f32], floor: f32) {
    for sample in samples {
        let abs = sample.abs();
        if abs <= floor {
            *sample = 0.0;
        } else {
            let reduced = abs - floor;
            *sample = reduced.copysign(*sample);
        }
    }
}

fn apply_agc(samples: &mut [f32], target_rms: f32, max_gain: f32) {
    let current_rms = rms(samples);
    if current_rms <= f32::EPSILON {
        return;
    }
    let gain = (target_rms / current_rms).clamp(0.1, max_gain);
    for sample in samples {
        *sample = (*sample * gain).clamp(-1.0, 1.0);
    }
}

fn apply_aec(samples: &mut [f32], reference: &[f32], reference_mix: f32) {
    if reference.is_empty() || reference_mix <= 0.0 {
        return;
    }
    let mix = reference_mix.clamp(0.0, 1.0);
    for (idx, sample) in samples.iter_mut().enumerate() {
        let reference_sample = reference[idx % reference.len()];
        *sample = (*sample - reference_sample * mix).clamp(-1.0, 1.0);
    }
}

fn apply_vad_gate(samples: &mut [f32], threshold: f32) -> bool {
    let detected = rms(samples) >= threshold.max(0.0);
    if !detected {
        for sample in samples {
            *sample = 0.0;
        }
    }
    detected
}

fn rms(samples: &[f32]) -> f32 {
    if samples.is_empty() {
        return 0.0;
    }
    let sum = samples
        .iter()
        .map(|value| value * value)
        .fold(0.0f32, |acc, value| acc + value);
    (sum / samples.len() as f32).sqrt()
}

#[cfg(test)]
mod tests {
    use super::{DspChain, DspConfig, DspStage, FIXED_DSP_ORDER};

    #[test]
    fn chain_order_is_fixed_and_security_reviewable() {
        let chain = DspChain::new(DspConfig::default());
        assert_eq!(chain.stage_order(), &FIXED_DSP_ORDER);
        assert_eq!(chain.stage_order()[0], DspStage::HighPassDcRemoval);
        assert_eq!(chain.stage_order()[4], DspStage::VadGate);
    }

    #[test]
    fn silent_frames_are_gated() {
        let chain = DspChain::new(DspConfig::default());
        let input = vec![0.0005f32; 960];
        let (processed, stats) = chain.process_frame(&input, &[]);
        assert!(!stats.voice_detected);
        assert!(processed.iter().all(|sample| *sample == 0.0));
    }

    #[test]
    fn voiced_frames_survive_gate() {
        let chain = DspChain::new(DspConfig::default());
        let input = vec![0.15f32; 960];
        let reference = vec![0.02f32; 960];
        let (processed, stats) = chain.process_frame(&input, &reference);
        assert!(stats.voice_detected);
        assert!(processed.iter().any(|sample| sample.abs() > 0.0));
        assert!(stats.output_rms > 0.0);
    }
}
