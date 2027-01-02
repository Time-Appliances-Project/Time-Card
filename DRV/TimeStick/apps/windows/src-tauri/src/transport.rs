use crate::policy;
use serde_json::{json, Value};
use std::{
    collections::VecDeque,
    sync::{Arc, Mutex},
    time::{Duration, Instant},
};
#[cfg(any(windows, target_os = "linux"))]
mod audio;
#[cfg(any(windows, target_os = "linux", test))]
mod clock;
#[cfg(any(windows, target_os = "linux"))]
mod ethernet_first;
#[cfg(any(windows, target_os = "linux"))]
#[cfg_attr(target_os = "linux", path = "transport/linux/factory.rs")]
mod factory;
#[cfg(any(windows, target_os = "linux"))]
#[cfg_attr(target_os = "linux", path = "transport/linux/host_ptm.rs")]
mod host_ptm;
#[cfg(any(windows, target_os = "linux"))]
#[cfg_attr(target_os = "linux", path = "transport/linux/midi.rs")]
mod midi;
#[cfg(any(windows, target_os = "linux"))]
#[cfg_attr(target_os = "linux", path = "transport/linux/peer.rs")]
mod peer;
#[cfg(target_os = "linux")]
mod included;
#[cfg(any(windows, target_os = "linux", test))]
mod signed;

#[derive(Default)]
pub struct Inbox {
    pub chunks: VecDeque<Vec<u8>>,
    pub bytes: usize,
    pub overflow: bool,
    pub fault: Option<String>,
    #[cfg(any(windows, target_os = "linux"))]
    firmware: signed::Capture,
    #[cfg(target_os = "linux")]
    included: included::Capture,
    #[cfg(any(windows, target_os = "linux"))]
    capture: Option<clock::Capture>,
}
pub struct Transport {
    #[cfg(any(windows, target_os = "linux"))]
    authorization: Option<signed::Authorization>,
    epoch: Option<String>,
    pulse: Instant,
    stops: Vec<Vec<u8>>,
    inbox: Arc<Mutex<Inbox>>,
    #[cfg(any(windows, target_os = "linux"))]
    midi: Option<midi::Connection>,
    #[cfg(any(windows, target_os = "linux"))]
    ptm: Option<host_ptm::Tracker>,
    #[cfg(any(windows, target_os = "linux"))]
    factory: factory::Factory,
    #[cfg(any(windows, target_os = "linux"))]
    audio: audio::Pulses,
    #[cfg(any(windows, target_os = "linux"))]
    peer: peer::Peer,
    #[cfg(any(windows, target_os = "linux"))]
    devices: Vec<(u64, midi::Device)>,
    #[cfg(any(windows, target_os = "linux"))]
    next_source_id: u64,
}
impl Transport {
    pub fn new() -> Self {
        Self {
            #[cfg(any(windows, target_os = "linux"))]
            authorization: None,
            epoch: None,
            pulse: Instant::now(),
            stops: vec![],
            inbox: Arc::new(Mutex::new(Inbox::default())),
            #[cfg(any(windows, target_os = "linux"))]
            midi: None,
            #[cfg(any(windows, target_os = "linux"))]
            ptm: None,
            #[cfg(any(windows, target_os = "linux"))]
            factory: factory::Factory::default(),
            #[cfg(any(windows, target_os = "linux"))]
            audio: audio::Pulses::default(),
            #[cfg(any(windows, target_os = "linux"))]
            peer: peer::Peer::default(),
            #[cfg(any(windows, target_os = "linux"))]
            devices: vec![],
            #[cfg(any(windows, target_os = "linux"))]
            next_source_id: 0,
        }
    }
    pub fn close(&mut self) {
        #[cfg(any(windows, target_os = "linux"))]
        self.audio.stop();
        #[cfg(any(windows, target_os = "linux"))]
        drop(self.ptm.take());
        #[cfg(any(windows, target_os = "linux"))]
        self.peer.stop();
        #[cfg(any(windows, target_os = "linux"))]
        if let Some(connection) = self.midi.take() {
            for stop in &self.stops {
                let _ = connection.send(stop);
            }
            connection.close();
        }
        self.stops.clear();
        self.epoch = None;
        if let Ok(mut q) = self.inbox.lock() {
            #[cfg(any(windows, target_os = "linux"))]
            { q.firmware = signed::Capture::default(); }
            q.chunks.clear();
            q.bytes = 0;
        }
    }
    pub fn watchdog(&mut self) {
        let overflow = self.inbox.lock().map(|q| q.overflow || q.fault.is_some()).unwrap_or(true);
        if self.epoch.is_some() && (self.pulse.elapsed() > Duration::from_secs(6) || overflow) {
            self.close();
        }
    }
    fn check(&self, a: &Value) -> Result<(), String> {
        if self.epoch.is_none() || a["epoch"].as_str() != self.epoch.as_deref() {
            Err("USB session expired. Reconnect Time Stick.".into())
        } else {
            Ok(())
        }
    }
    pub fn dispatch(&mut self, method: &str, a: &Value) -> Result<Value, String> {
        #[cfg(any(windows, target_os = "linux"))]
        if matches!(method, "open" | "sources" | "factoryDevices") && self.factory.busy() {
            return Err("Wait for first-time setup to finish.".into());
        }
        match method {
            #[cfg(any(windows, target_os = "linux"))]
            "firmwareTrustedKeys" => Ok(signed::keys()),
            #[cfg(any(windows, target_os = "linux"))]
            "signedFirmwareBenchTarget" => Ok(signed::bench_recovery_target()),
            #[cfg(any(windows, target_os = "linux"))]
            "firmwareVerifySignature" => Ok(json!(signed::verify(a))),
            #[cfg(any(windows, target_os = "linux"))]
            "prepareSignedUpdate" => {
                self.check(a)?;
                let q=self.inbox.lock().map_err(|_| "USB queue unavailable")?;
                if !self.stops.is_empty() || q.capture.is_some() || q.overflow || q.fault.is_some() { return Err("Stop timing before preparing firmware.".into()); }
                self.authorization=None;
                let authorization=signed::Authorization::prepare(a,&q.firmware)?;
                let receipt=authorization.receipt();
                self.authorization=Some(authorization);
                Ok(receipt)
            }
            #[cfg(target_os = "linux")]
            "includedFirmwarePackage" => included::package(),
            #[cfg(target_os = "linux")]
            "verifyIncludedFirmwareSignature" => included::verify(a),
            #[cfg(any(windows, target_os = "linux"))]
            "factoryDevices" => {
                if self.epoch.is_some() {
                    Ok(
                        json!({"available":true,"devices":[], "reason":"Disconnect timing to use factory setup."}),
                    )
                } else {
                    self.factory.devices()
                }
            }
            #[cfg(any(windows, target_os = "linux"))]
            "factoryStatus" => self.factory.status(),
            #[cfg(any(windows, target_os = "linux"))]
            "factoryInstall" => {
                let id = a["id"].as_str().ok_or("Select one stick")?;
                if self.epoch.is_some() && !matches!(startup_request(id), Some(["startup-check" | "startup-receipt", _])) {
                    return Err("Disconnect timing before first-time setup.".into());
                }
                self.factory.start(id)
            }
            #[cfg(any(windows, target_os = "linux"))]
            "ethernetAdapters" => peer::adapters(),
            #[cfg(any(windows, target_os = "linux"))]
            "ethernetPeerStart" => {
                self.check(a)?;
                self.peer.start(a)
            }
            #[cfg(any(windows, target_os = "linux"))]
            "ethernetPeerStatus" => self.peer.status(),
            #[cfg(any(windows, target_os = "linux"))]
            "ethernetPeerStop" => {
                self.peer.stop();
                self.peer.status()
            }
            #[cfg(any(windows, target_os = "linux"))]
            "hostPtmFrame" => {
                self.check(a)?;
                if self.ptm.is_none() {
                    let container = &self.midi.as_ref().ok_or("USB session closed")?.container;
                    self.ptm = Some(host_ptm::Tracker::open(container)?);
                }
                self.ptm
                    .as_ref()
                    .ok_or("USB tracker unavailable")?
                    .observe()
            }
            #[cfg(any(windows, target_os = "linux"))]
            "hostPtmStop" => {
                self.check(a)?;
                self.ptm.take();
                Ok(Value::Null)
            }
            #[cfg(any(windows, target_os = "linux"))]
            "clockNow" => Ok(json!({"now":clock::now().to_string()})),
            #[cfg(any(windows, target_os = "linux"))]
            "clockExchange" => clock::exchange(self, a),
            #[cfg(any(windows, target_os = "linux"))]
            "pulseStatus" | "pulseStop" | "pulsePreview" => self.audio.dispatch(method, a),
            #[cfg(any(windows, target_os = "linux"))]
            "pulseStart" | "pulseConfidence" | "pulseSchedule" => {
                if self.epoch.is_none() {
                    return Err("Connect the Time Stick before scheduling pulses.".into());
                }
                self.audio.dispatch(method, a)
            }
            "sources" => {
                if !self.stops.is_empty() {
                    return Err(
                        "Stop the active timing session before scanning USB devices.".into(),
                    );
                }
                #[cfg(any(windows, target_os = "linux"))]
                {
                    self.devices.clear();
                    for device in midi::devices()? {
                        self.next_source_id = self
                            .next_source_id
                            .checked_add(1)
                            .filter(|n| *n < 1 << 52)
                            .ok_or("Restart Time Card Studio to refresh USB identifiers")?;
                        self.devices.push((self.next_source_id, device));
                    }
                    return Ok(json!(self
                        .devices
                        .iter()
                        .map(|(id, d)| {
                            #[cfg(target_os = "linux")]
                            return json!({"id":id,"name":d.name,"serial":d.container.split('@').next()});
                            #[cfg(windows)]
                            return json!({"id":id,"name":d.name,"serial":d.serial});
                        })
                        .collect::<Vec<_>>()));
                }
                #[cfg(not(any(windows, target_os = "linux")))]
                {
                    Ok(json!([]))
                }
            }
            "open" => {
                self.close();
                #[cfg(any(windows, target_os = "linux"))]
                {
                    let id = a["id"].as_u64().ok_or("Invalid device selection")?;
                    let selected = self
                        .devices
                        .iter()
                        .find(|d| d.0 == id)
                        .map(|d| &d.1)
                        .ok_or("Scan USB devices before connecting")?;
                    let fresh = midi::devices()?;
                    let d = fresh
                        .iter()
                        .find(|d| d.input == selected.input && d.output == selected.output)
                        .ok_or("USB device detached")?;
                    self.inbox = Arc::new(Mutex::new(Inbox::default()));
                    self.midi = Some(midi::Connection::open(d, self.inbox.clone())?);
                    let epoch = uuid::Uuid::new_v4().to_string();
                    self.epoch = Some(epoch.clone());
                    self.pulse = Instant::now();
                    return Ok(json!({"epoch":epoch,"name":d.name}));
                }
                #[cfg(not(any(windows, target_os = "linux")))]
                {
                    Err("Native USB timing is unavailable on this platform.".into())
                }
            }
            "poll" => {
                let mut q = self.inbox.lock().map_err(|_| "USB queue unavailable")?;
                let chunks: Vec<_> = if self.check(a).is_ok() {
                    q.bytes = 0;
                    q.chunks.drain(..).collect()
                } else {
                    vec![]
                };
                Ok(
                    json!({"connected":self.check(a).is_ok() && q.fault.is_none(),"reason":q.fault,"chunks":chunks,"overflow":if q.overflow {1} else {0}}),
                )
            }
            "pulse" => {
                self.check(a)?;
                self.pulse = Instant::now();
                Ok(Value::Null)
            }
            #[cfg(any(windows, target_os = "linux"))]
            "ethernetFirstTargets" | "ethernetFirstReset" => {
                if self.epoch.is_some() || self.factory.busy() {
                    return Err("Disconnect timing before switching from USB Ethernet.".into());
                }
                if method == "ethernetFirstTargets" { ethernet_first::targets() } else { ethernet_first::reset(a) }
            }
            "write" | "writeIncluded" | "writeSigned" | "writeBootTiming" => {
                self.check(a)?;
                let b = bytes(&a["bytes"])?;
                let allowed = method == "write" && policy::allowed(&b, false);
                #[cfg(any(windows, target_os = "linux"))]
                let allowed = allowed || (method == "writeBootTiming" && self.stops.is_empty() && {
                    let q = self.inbox.lock().map_err(|_| "USB queue unavailable")?;
                    q.capture.is_none() && !q.overflow && q.fault.is_none() && policy::boot_timing(&b)
                });
                #[cfg(target_os = "linux")]
                let allowed = allowed || (method == "writeIncluded" && self.stops.is_empty() &&
                    self.inbox.lock().map_err(|_| "USB queue unavailable")?.included.permits(&b,
                        a["serial"].as_str().ok_or("Missing serial")?, a["mac"].as_str().ok_or("Missing MAC")?)?);
                #[cfg(any(windows, target_os = "linux"))]
                let allowed = allowed || (method == "writeSigned" && self.stops.is_empty() && {
                    let q=self.inbox.lock().map_err(|_| "USB queue unavailable")?;
                    q.capture.is_none() && !q.overflow && q.fault.is_none() && self.authorization.as_ref().is_some_and(|auth|auth.permits(a,&b,&q.firmware))
                });
                if !allowed {
                    return Err("USB request is not permitted by device policy.".into());
                }
                #[cfg(any(windows, target_os = "linux"))]
                self.inbox.lock().map_err(|_| "USB queue unavailable")?.firmware.sent(&b);
                #[cfg(any(windows, target_os = "linux"))]
                if let Err(error) = self.midi.as_ref().ok_or("USB output closed")?.send(&b) {
                    self.close(); return Err(error);
                }
                Ok(Value::Null)
            }
            "guard" => {
                self.check(a)?;
                let frames = a["frames"].as_array().ok_or("Invalid shutdown frames")?;
                if frames.len() > 2 {
                    return Err("Too many shutdown frames".into());
                }
                let next: Vec<_> = frames.iter().map(bytes).collect::<Result<_, _>>()?;
                if !next.iter().all(|f| policy::allowed(f, true)) {
                    return Err("Invalid shutdown request".into());
                }
                self.stops = next;
                Ok(Value::Null)
            }
            "close" => {
                if self.check(a).is_ok() {
                    self.close();
                }
                Ok(Value::Null)
            }
            _ => Err("Unsupported native operation.".into()),
        }
    }
}
fn bytes(a: &Value) -> Result<Vec<u8>, String> {
    let a = a.as_array().ok_or("Expected MIDI bytes")?;
    if a.len() > 848 {
        return Err("MIDI request too large".into());
    }
    a.iter()
        .map(|v| {
            v.as_u64()
                .filter(|v| *v < 256)
                .map(|v| v as u8)
                .ok_or("Invalid MIDI byte".into())
        })
        .collect()
}

/// Startup has no arbitrary bus, URL, image path or flash address arguments.
#[cfg(any(windows, target_os = "linux", test))]
fn startup_request(id: &str) -> Option<[&str; 2]> {
    let (action, target) = id.split_once(':')?;
    let (serial, suffix) = target.split_once(':')?;
    let (mac, attempt) = suffix.split_once(':')?;
    let lower_hex = |v: &str| v.bytes().all(|c| c.is_ascii_hexdigit() && !c.is_ascii_uppercase());
    (matches!(action, "startup-check" | "startup" | "startup-receipt")
        && serial.len() == 8
        && serial.bytes().all(|c| c.is_ascii_hexdigit())
        && mac.len() == 12 && lower_hex(mac)
        && attempt.len() == 32 && lower_hex(attempt))
        .then_some([action, target])
}

#[test]
fn startup_helper_selection() {
    let target = "000032DB:cc47920032db:0123456789abcdef0123456789abcdef";
    for command in ["startup", "startup-check", "startup-receipt"] {
        let valid = format!("{command}:{target}");
        assert_eq!(startup_request(&valid), Some([command, target]));
        assert_eq!(startup_request(&format!("{valid}:x")), None);
        assert_eq!(startup_request(&valid.replace("abc", "../")), None);
    }
    assert_eq!(startup_request(&format!("other:{target}")), None);
}
