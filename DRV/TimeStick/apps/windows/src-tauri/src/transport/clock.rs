use crate::policy;
#[cfg(any(windows, target_os = "linux"))]
use serde_json::{json, Value};
use std::sync::mpsc::SyncSender;
#[cfg(any(windows, target_os = "linux"))]
use std::{
    time::{SystemTime, UNIX_EPOCH},
};
#[cfg(windows)]
use std::{sync::OnceLock, time::Instant};

#[cfg(windows)]
pub fn now() -> u64 {
    static START: OnceLock<Instant> = OnceLock::new();
    START.get_or_init(Instant::now).elapsed().as_nanos() as u64
}

#[cfg(target_os = "linux")]
pub fn now() -> u64 {
    // Shared with the isolated host USB clock service. Process-relative clocks
    // cannot be used to correlate observations made in different processes.
    let mut t = libc::timespec { tv_sec: 0, tv_nsec: 0 };
    assert_eq!(unsafe { libc::clock_gettime(libc::CLOCK_MONOTONIC, &mut t) }, 0);
    t.tv_sec as u64 * 1_000_000_000 + t.tv_nsec as u64
}

#[cfg(any(windows, target_os = "linux"))]
pub fn utc_pair() -> Result<(u128, u64), String> {
    let before = now();
    let utc = SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map_err(|e| e.to_string())?
        .as_nanos();
    let after = now();
    if after - before >= 1_000_000 {
        return Err("System clock observation was delayed.".into());
    }
    Ok((utc, before + (after - before) / 2))
}

pub struct Capture {
    request: Vec<u8>,
    sent: u64,
    first: u64,
    partial: Vec<u8>,
    result: SyncSender<(Vec<u8>, u64)>,
}
impl Capture {
    pub fn new(request: Vec<u8>, sent: u64, result: SyncSender<(Vec<u8>, u64)>) -> Self {
        Self {
            request,
            sent,
            first: 0,
            partial: Vec::new(),
            result,
        }
    }
    pub fn feed(&mut self, chunk: &[u8], received: u64) {
        for &byte in chunk {
            match byte {
                248..=255 => continue,
                240 => {
                    self.partial.clear();
                    self.first = received;
                    self.partial.push(byte);
                }
                _ if self.partial.is_empty() => continue,
                247 => {
                    self.partial.push(byte);
                    if let Some(payload) = self.reply() {
                        let _ = self.result.try_send((payload, self.first));
                    }
                    self.partial.clear();
                }
                0..=127 if self.partial.len() < 139 => self.partial.push(byte),
                _ => self.partial.clear(),
            }
        }
    }
    fn reply(&self) -> Option<Vec<u8>> {
        let wire = &self.partial;
        if self.first < self.sent || !matches!(wire.len(), 76 | 140) || wire[5..7] != [3, 33] {
            return None;
        }
        let frame = policy::raw(wire).ok()?;
        let b = policy::checked_payload(&frame)?;
        (b[..9] == self.request[..9]
            && b[22..28] == self.request[16..22]
            && (b.len() == 64) == (self.request[8] == 8))
            .then(|| b.to_vec())
    }
}

#[cfg(any(windows, target_os = "linux"))]
pub fn exchange(transport: &mut super::Transport, args: &Value) -> Result<Value, String> {
    transport.check(args)?;
    let wire = super::bytes(&args["bytes"])?;
    if !policy::allowed(&wire, false) || wire[5..7] != [3, 32] {
        return Err("Invalid clock request.".into());
    }
    let raw = policy::raw(&wire)?;
    if !matches!(raw[8], 2 | 8 | 9 | 10) || (raw[8] == 2 && raw[9] != 4) {
        return Err("Invalid clock operation.".into());
    }
    let midi = transport.midi.as_ref().ok_or("USB output closed")?;
    let (utc, host) = utc_pair()?;
    let (tx, rx) = std::sync::mpsc::sync_channel(1);
    let mut q = transport
        .inbox
        .lock()
        .map_err(|_| "USB queue unavailable")?;
    let sent = now();
    #[cfg(windows)]
    q.firmware.sent(&wire);
    q.capture = Some(Capture::new(raw, sent, tx));
    drop(q);
    let reply = midi.send(&wire).and_then(|_| {
        rx.recv_timeout(std::time::Duration::from_millis(400))
            .map_err(|_| "Time Stick clock reply timed out.".to_string())
    });
    transport
        .inbox
        .lock()
        .map_err(|_| "USB queue unavailable")?
        .capture = None;
    let (raw, received) = reply?;
    Ok(
        json!({"raw":raw, "sent":sent.to_string(), "received":received.to_string(),
        "wallNs":utc.to_string(), "wallHost":host.to_string()}),
    )
}
#[cfg(test)]
mod tests {
    use super::*;
    fn frame(payload: &[u8], version: u8, kind: u8) -> Vec<u8> {
        let mut crc = 0xffffu16;
        for byte in payload {
            crc ^= u16::from(*byte) << 8;
            for _ in 0..8 {
                crc = (crc << 1) ^ if crc & 0x8000 != 0 { 0x1021 } else { 0 };
            }
        }
        let mut wire = vec![240, 125, 84, 83, 75, version, kind];
        for b in payload.iter().chain(crc.to_le_bytes().iter()) {
            wire.extend([b & 127, b >> 7]);
        }
        wire.push(247);
        wire
    }
    fn command(op: u8, profile: u8) -> Vec<u8> {
        let mut b = vec![0; if matches!(op, 7 | 9 | 10) { 30 } else { 22 }];
        b[0] = 41;
        b[4] = 1;
        b[8] = op;
        b[9] = profile;
        b[10] = 42;
        b[16] = 0xcc;
        b
    }
    #[test]
    fn rate_servo_and_ptm_packets_remain_bounded() {
        let mut rate = command(5, 1);
        rate[12] = 4;
        assert!(policy::allowed(&frame(&rate, 3, 32), false));
        rate[12] = 8;
        assert!(!policy::allowed(&frame(&rate, 3, 32), false));
        let mut correction = command(7, 3);
        correction[22] = 1;
        assert!(policy::allowed(&frame(&correction, 3, 32), false));
        assert!(!policy::allowed(&frame(&correction, 3, 32), true));
        correction[12..16].copy_from_slice(&100001i32.to_le_bytes());
        assert!(!policy::allowed(&frame(&correction, 3, 32), false));
        let mut ptm = command(9, 1);
        ptm.truncate(22);
        ptm[10] = 0;
        assert!(policy::allowed(&frame(&ptm, 6, 64), false));
        ptm[8] = 6;
        ptm[12..16].copy_from_slice(&9600u32.to_le_bytes());
        assert!(!policy::allowed(&frame(&ptm, 6, 64), false));
        ptm[11] = 1;
        assert!(policy::allowed(&frame(&ptm, 6, 64), false));
        ptm[11] = 0;
        ptm[8] = 3;
        ptm[12..16].fill(0);
        assert!(policy::allowed(&frame(&ptm, 6, 64), true));
        ptm[8] = 7;
        assert!(!policy::allowed(&frame(&ptm, 6, 64), false));
    }
    #[test]
    fn capture_requires_identity_crc_and_start_after_send() {
        let request = command(8, 1);
        let (tx, rx) = std::sync::mpsc::sync_channel(1);
        let mut c = Capture::new(request.clone(), 100, tx);
        let mut reply = vec![0; 64];
        reply[..9].copy_from_slice(&request[..9]);
        reply[22..28].copy_from_slice(&request[16..22]);
        let wire = frame(&reply, 3, 33);
        c.feed(&wire[..16], 99);
        c.feed(&wire[16..], 101);
        let mut other = reply.clone();
        other[22] ^= 2;
        c.feed(&frame(&other, 3, 33), 113);
        let mut corrupt = wire.clone();
        corrupt[18] ^= 1;
        c.feed(&corrupt, 114);
        assert!(rx.try_recv().is_err());
        c.feed(&wire[..16], 120);
        c.feed(&[248], 121);
        c.feed(&wire[16..], 133);
        assert_eq!(rx.try_recv().unwrap(), (reply, 120));
    }
}
