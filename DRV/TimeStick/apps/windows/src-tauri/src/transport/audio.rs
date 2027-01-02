use super::clock::now;
use serde_json::{json, Value};
use std::{
    sync::{Arc, Mutex},
    time::Duration,
};

#[cfg(windows)]
#[link(name = "winmm")]
extern "system" {
    fn PlaySoundW(sound: *const u16, module: *mut std::ffi::c_void, flags: u32) -> i32;
    fn waveOutGetNumDevs() -> u32;
}

fn waveform(ms: f64) -> Vec<u8> {
    let frames = (ms * 48.0).round() as usize;
    let bytes = (2 * frames) as u32;
    let mut wave = Vec::with_capacity(44 + bytes as usize);
    wave.extend(b"RIFF");
    wave.extend((36 + bytes).to_le_bytes());
    wave.extend(b"WAVEfmt ");
    wave.extend(16u32.to_le_bytes());
    wave.extend(1u16.to_le_bytes());
    wave.extend(1u16.to_le_bytes());
    wave.extend(48000u32.to_le_bytes());
    wave.extend(96000u32.to_le_bytes());
    wave.extend(2u16.to_le_bytes());
    wave.extend(16u16.to_le_bytes());
    wave.extend(b"data");
    wave.extend(bytes.to_le_bytes());
    for i in 0..frames {
        let taper = i.min(frames - 1 - i).min(48) as f64 / 48.0;
        let phase = (i % 48) as f64 * std::f64::consts::TAU / 48.0;
        wave.extend(((phase.sin() * taper * 8192.0) as i16).to_le_bytes());
    }
    wave
}
#[cfg(windows)]
fn play(wave: &[u8]) -> bool {
    // Synchronous SND_MEMORY | SND_NODEFAULT keeps the RIFF buffer alive through playback.
    unsafe { PlaySoundW(wave.as_ptr().cast(), std::ptr::null_mut(), 6) != 0 }
}
#[cfg(target_os = "linux")]
extern "C" {
    fn ispcs_audio_probe() -> i32;
    fn ispcs_audio_play(bytes: *const u8, length: usize) -> i32;
}
#[cfg(target_os = "linux")]
fn play(wave: &[u8]) -> bool {
    wave.len() > 44 && unsafe { ispcs_audio_play(wave[44..].as_ptr(), wave.len() - 44) == 0 }
}
#[cfg(windows)]
fn available() -> bool { unsafe { waveOutGetNumDevs() > 0 } }
#[cfg(target_os = "linux")]
fn available() -> bool { unsafe { ispcs_audio_probe() == 0 } }

#[derive(Default)]
struct State {
    active: bool,
    generation: u64,
    until: u64,
    last: u64,
    advance: i64,
    wave: Arc<Vec<u8>>,
    played: u64,
    scheduled: u64,
    error: Option<String>,
}
#[derive(Default)]
pub struct Pulses(Arc<Mutex<State>>);
fn timestamp(a: &Value, field: &str) -> Result<u64, String> {
    a[field]
        .as_str()
        .and_then(|v| v.parse().ok())
        .ok_or_else(|| format!("Invalid {field} timestamp."))
}
fn confidence(a: &Value) -> Result<u64, String> {
    let until = timestamp(a, "until")?;
    let t = now();
    if until <= t || until - t > 1_000_000_000 {
        return Err("Clock confidence expired.".into());
    }
    Ok(until)
}
impl Pulses {
    pub fn stop(&self) {
        if let Ok(mut s) = self.0.lock() {
            s.active = false;
            s.generation = s.generation.wrapping_add(1);
        }
    }
    pub fn dispatch(&self, method: &str, a: &Value) -> Result<Value, String> {
        let mut s = self.0.lock().map_err(|_| "Audio state unavailable")?;
        if s.active && now() >= s.until {
            s.active = false;
            s.error = Some("Pulse clock confidence expired.".into());
        }
        match method {
            "pulseStop" => {
                drop(s);
                self.stop();
            }
            "pulseStatus" => {
                return Ok(
                    json!({"active":s.active,"ready":s.active,"scheduled":s.scheduled,"audioPlayedBack":s.played,
                "sampleRate":48000,"audioPresentationLatencyMs":Value::Null,"capabilities":{"audio":available(),"vibration":false,"flashlight":false},"error":s.error}),
                )
            }
            "pulseStart" | "pulsePreview" => {
                let duration = a["durationMs"].as_f64().unwrap_or(80.0);
                let advance = a["audioAdvanceMs"].as_f64().unwrap_or(0.0);
                if s.active
                    || a["audio"] != true
                    || a["vibration"] == true
                    || a["flashlight"] == true
                    || !(5.0..=100.0).contains(&duration)
                    || !(-100.0..=100.0).contains(&advance)
                    || !available()
                {
                    return Err(
                        "Select an available audio output and stop active pulses first.".into(),
                    );
                }
                let wave = Arc::new(waveform(duration));
                if method == "pulsePreview" {
                    drop(s);
                    if !play(&wave) {
                        return Err("Audio playback failed.".into());
                    }
                } else {
                    *s = State {
                        active: true,
                        generation: s.generation.wrapping_add(1),
                        until: confidence(a)?,
                        wave,
                        advance: (advance * 1e6).round() as i64,
                        ..State::default()
                    };
                }
            }
            "pulseConfidence" => {
                if !s.active {
                    return Err("Audio scheduler is stopped.".into());
                }
                s.until = confidence(a)?;
            }
            "pulseSchedule" => {
                let host = timestamp(a, "host")?;
                let wake = host.saturating_add_signed(-s.advance);
                let current = now();
                if !s.active || host <= s.last || wake <= current || wake - current > 1_300_000_000
                {
                    return Err("Audio deadline unavailable.".into());
                }
                let state = self.0.clone();
                let generation = s.generation;
                s.last = host;
                s.scheduled += 1;
                std::thread::spawn(move || {
                    std::thread::sleep(Duration::from_nanos(wake.saturating_sub(now())));
                    let Ok(mut s) = state.lock() else { return };
                    if !s.active || s.generation != generation {
                        return;
                    }
                    let t = now();
                    if t >= s.until || t.saturating_sub(wake) > 20_000_000 {
                        s.error = Some("Missed the audio deadline.".into());
                        s.active = false;
                        return;
                    }
                    // Serialize the last cancellation check and playback. Stop waits at most one short tone.
                    if play(&s.wave) {
                        s.played += 1;
                    } else {
                        s.active = false;
                        s.error = Some("Audio playback failed.".into());
                    }
                });
            }
            _ => return Err("Unsupported pulse operation.".into()),
        }
        Ok(Value::Null)
    }
}
