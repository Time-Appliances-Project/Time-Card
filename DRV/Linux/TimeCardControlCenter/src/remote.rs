//! Shared protocol-1 SSH client for Windows, macOS and Linux hardware hosts.
use std::io::{BufRead, BufReader, Read, Write};
use std::process::{Child, Command, Stdio};
use std::sync::{Arc, Mutex, mpsc};
use std::thread;
use std::time::Duration;

use serde_json::{Value, json};

use crate::{TimeCardBackend, TimeCardSnapshot};

pub const MAC_HELPER: &str =
    "/Applications/TimeCardTerminalBridge.app/Contents/MacOS/timecard-terminal-bridge";
pub const LINUX_HELPER: &str = "/usr/local/bin/timecard-remote-bridge";

fn base64(bytes: &[u8]) -> String {
    const CHARS: &[u8] = b"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";
    let mut result = String::new();
    for chunk in bytes.chunks(3) {
        let n = (u32::from(chunk[0]) << 16)
            | (u32::from(*chunk.get(1).unwrap_or(&0)) << 8)
            | u32::from(*chunk.get(2).unwrap_or(&0));
        for (index, shift) in [18, 12, 6, 0].iter().enumerate() {
            result.push(if index > chunk.len() {
                '='
            } else {
                CHARS[((n >> shift) & 63) as usize] as char
            });
        }
    }
    result
}

pub fn ssh_arguments(host: &str, helper: &str) -> Result<Vec<String>, String> {
    if host.is_empty()
        || host.len() > 255
        || host.starts_with('-')
        || !host
            .bytes()
            .all(|c| c.is_ascii_alphanumeric() || b"@._:-[]".contains(&c))
    {
        return Err("Use an SSH alias or user@host without options or shell characters".into());
    }
    if helper.is_empty() || helper.len() > 4096 || helper.chars().any(char::is_control) {
        return Err("Invalid absolute helper path".into());
    }
    let windows = helper.len() >= 3
        && helper.as_bytes()[0].is_ascii_alphabetic()
        && helper.as_bytes()[1] == b':'
        && b"/\\".contains(&helper.as_bytes()[2]);
    let command = if windows {
        let script = format!("& '{}'", helper.replace('\'', "''"));
        let bytes = script
            .encode_utf16()
            .flat_map(u16::to_le_bytes)
            .collect::<Vec<_>>();
        format!(
            "powershell.exe -NoLogo -NoProfile -NonInteractive -EncodedCommand {}",
            base64(&bytes)
        )
    } else if helper.starts_with('/') {
        format!("'{}'", helper.replace('\'', "'\\''"))
    } else {
        return Err("Use an absolute remote executable path".into());
    };
    Ok([
        "-T",
        "-o",
        "BatchMode=yes",
        "-o",
        "StrictHostKeyChecking=yes",
        "-o",
        "ConnectTimeout=8",
        "-o",
        "ServerAliveInterval=5",
        "-o",
        "ServerAliveCountMax=2",
        "-o",
        "ForwardAgent=no",
        "-o",
        "ClearAllForwardings=yes",
        "--",
        host,
        &command,
    ]
    .map(str::to_owned)
    .to_vec())
}

type Exchange = (Vec<u8>, mpsc::SyncSender<Result<Value, String>>);
struct Transport {
    child: Arc<Mutex<Child>>,
    requests: mpsc::SyncSender<Exchange>,
}
impl Transport {
    fn start(host: &str, helper: &str) -> Result<Self, String> {
        let mut child =
            Command::new(std::env::var_os("STUDIO_SSH").unwrap_or_else(|| "/usr/bin/ssh".into()))
                .args(ssh_arguments(host, helper)?)
                .stdin(Stdio::piped())
                .stdout(Stdio::piped())
                .stderr(Stdio::piped())
                .spawn()
                .map_err(|e| format!("Cannot start OpenSSH: {e}"))?;
        let mut input = child.stdin.take().ok_or("Missing SSH input")?;
        let output = child.stdout.take().ok_or("Missing SSH output")?;
        let mut errors = child.stderr.take().ok_or("Missing SSH diagnostics")?;
        let diagnostic = Arc::new(Mutex::new(String::new()));
        let diagnostic_writer = Arc::clone(&diagnostic);
        thread::spawn(move || {
            let mut bytes = [0_u8; 4096];
            while let Ok(n) = errors.read(&mut bytes) {
                if n == 0 {
                    break;
                }
                if let Ok(mut text) = diagnostic_writer.lock() {
                    text.push_str(&String::from_utf8_lossy(&bytes[..n]));
                    if text.len() > 16384 {
                        text.clear();
                    }
                }
            }
        });
        let (requests, receiver) = mpsc::sync_channel::<Exchange>(1);
        thread::spawn(move || {
            let mut reader = BufReader::new(output);
            while let Ok((bytes, result)) = receiver.recv() {
                let response = (|| {
                    input
                        .write_all(&bytes)
                        .and_then(|()| input.flush())
                        .map_err(|e| e.to_string())?;
                    let mut bytes = Vec::new();
                    reader
                        .by_ref()
                        .take(2_097_153)
                        .read_until(b'\n', &mut bytes)
                        .map_err(|e| e.to_string())?;
                    if bytes.len() > 2_097_152 || bytes.last() != Some(&b'\n') {
                        return Err("Bridge exited or sent an invalid frame".into());
                    }
                    let response: Value =
                        serde_json::from_slice(&bytes).map_err(|e| e.to_string())?;
                    if response["protocol"] != 1 || !response["ok"].is_boolean() {
                        return Err("Unsupported remote protocol".into());
                    }
                    if response["ok"] != true {
                        return Err(response["error"]
                            .as_str()
                            .unwrap_or("Remote request failed")
                            .to_owned());
                    }
                    Ok(response["data"].clone())
                })();
                let failed = response.is_err();
                let response = response.map_err(|error| {
                    let detail = diagnostic.lock().map(|s| s.clone()).unwrap_or_default();
                    format!("{error}. {detail}")
                });
                if result.send(response).is_err() || failed {
                    break;
                }
            }
        });
        Ok(Self {
            child: Arc::new(Mutex::new(child)),
            requests,
        })
    }
    fn request(&self, value: &Value) -> Result<Value, String> {
        let mut bytes = serde_json::to_vec(value).map_err(|e| e.to_string())?;
        if bytes.len() >= 131_072 {
            return Err("Request exceeds 128 KiB".into());
        }
        bytes.push(b'\n');
        let (tx, rx) = mpsc::sync_channel(1);
        self.requests
            .try_send((bytes, tx))
            .map_err(|_| "SSH channel is closed or busy".to_owned())?;
        rx.recv_timeout(Duration::from_secs(35))
            .map_err(|_| "SSH timed out; reconnect explicitly. No automatic retry".to_owned())?
    }
}
impl Drop for Transport {
    fn drop(&mut self) {
        if let Ok(mut child) = self.child.lock() {
            let _ = child.kill();
            let _ = child.wait();
        }
    }
}

pub struct RemoteTimeCardBackend {
    host: String,
    helper: String,
    selected: String,
    devices: Vec<String>,
    transport: Option<Transport>,
    failure: Option<String>,
}
impl RemoteTimeCardBackend {
    #[must_use]
    pub fn new(host: String, helper: String) -> Self {
        Self {
            host,
            helper,
            selected: String::new(),
            devices: Vec::new(),
            transport: None,
            failure: None,
        }
    }
    #[must_use]
    pub fn with_device(mut self, device: String) -> Self {
        if !device.is_empty() && device.parse::<u64>().is_err() {
            self.failure = Some("Invalid remote card ID".into());
        }
        self.selected = device;
        self
    }
    fn poll(&mut self) -> Result<TimeCardSnapshot, String> {
        if let Some(error) = &self.failure {
            return Err(error.clone());
        }
        if self.transport.is_none() {
            self.transport = Some(Transport::start(&self.host, &self.helper)?);
        }
        let mut request = json!({"op":"snapshot"});
        if !self.selected.is_empty() {
            request["service"] = json!(self.selected);
        }
        let data = self
            .transport
            .as_ref()
            .ok_or("Missing SSH channel")?
            .request(&request)?;
        let snapshot = convert_snapshot(&data, &self.selected, &self.host)?;
        self.devices.clone_from(&snapshot.available_devices);
        if snapshot.connected {
            self.selected.clone_from(&snapshot.device_id);
        }
        Ok(snapshot)
    }
}
impl TimeCardBackend for RemoteTimeCardBackend {
    fn backend_name(&self) -> &'static str {
        "Remote Time Card over SSH"
    }
    fn selected_device(&self) -> &str {
        &self.selected
    }
    fn set_selected_device(&mut self, device_id: &str) {
        if self.devices.iter().any(|d| d == device_id) {
            self.selected = device_id.to_owned();
        }
    }
    fn available_devices(&self) -> Vec<String> {
        self.devices.clone()
    }
    fn read_snapshot(&mut self) -> TimeCardSnapshot {
        match self.poll() {
            Ok(snapshot) => snapshot,
            Err(error) => {
                self.failure = Some(error.clone());
                self.transport = None;
                TimeCardSnapshot {
                    backend_name: self.backend_name().into(),
                    errors: vec![error],
                    ..TimeCardSnapshot::default()
                }
            }
        }
    }
}

pub fn convert_snapshot(
    data: &Value,
    selected: &str,
    host: &str,
) -> Result<TimeCardSnapshot, String> {
    let cards = data["cards"]
        .as_array()
        .filter(|a| a.len() <= 128)
        .ok_or("Invalid remote card inventory")?;
    let mut ids = Vec::new();
    for card in cards {
        let id = card["id"].as_str().ok_or("Invalid card ID")?;
        if id.parse::<u64>().is_err()
            || card["name"].as_str().is_none()
            || ids.iter().any(|v| v == id)
        {
            return Err("Invalid or duplicate card ID".into());
        }
        ids.push(id.to_owned());
    }
    let connected = data["connected"]
        .as_bool()
        .ok_or("Missing connection state")?;
    let service = data["service"].as_str().unwrap_or_default();
    let mut snapshot = TimeCardSnapshot {
        connected,
        backend_name: format!(
            "Remote {} via SSH ({host})",
            data["platform"].as_str().unwrap_or("host")
        ),
        available_devices: ids,
        device_id: service.into(),
        board_profile: data["board"].as_str().unwrap_or_default().into(),
        serial_number: data["serial"].as_str().unwrap_or_default().into(),
        clock_source: data["clock"]["name"].as_str().unwrap_or_default().into(),
        gnss_state: data["gnss_fix"].as_str().unwrap_or_default().into(),
        timestamp_method:
            "Hardware-host acquisition bracket. SSH latency is separate. Raw PHC epoch unqualified"
                .into(),
        ..TimeCardSnapshot::default()
    };
    if connected {
        if !snapshot.available_devices.iter().any(|id| id == service)
            || !selected.is_empty() && selected != service
        {
            return Err("Remote card retargeted unexpectedly".into());
        }
        let seconds = data["phc_seconds"]
            .as_str()
            .and_then(|v| v.parse::<u64>().ok())
            .ok_or("Invalid PHC seconds")?;
        let ns = data["phc_nanoseconds"]
            .as_u64()
            .filter(|v| *v < 1_000_000_000)
            .ok_or("Invalid PHC nanoseconds")?;
        snapshot.raw_phc = format!("{seconds}.{ns:09} (raw epoch)");
        snapshot.sample_window_nanoseconds = data["sample_window_ns"].as_i64().filter(|n| *n >= 0);
        // Never turn raw PHC metadata into an asserted UTC/TAI timestamp or a
        // client-host offset. Their epochs and clock domains are independent.
    }
    snapshot.capabilities = data["capabilities"]
        .as_array()
        .map(|a| {
            a.iter()
                .filter_map(Value::as_str)
                .map(str::to_owned)
                .collect()
        })
        .unwrap_or_default();
    for route in data["sma"].as_array().into_iter().flatten() {
        snapshot.sma_states.push(format!(
            "SMA{}: {} {}",
            route["connector"],
            route["direction"].as_str().unwrap_or("unknown"),
            route["function_name"].as_str().unwrap_or("unavailable")
        ));
    }
    for counter in data["frequency"].as_array().into_iter().flatten() {
        snapshot.frequency_counter_states.push(counter.to_string());
    }
    snapshot.errors = data["errors"]
        .as_array()
        .map(|a| {
            a.iter()
                .filter_map(Value::as_str)
                .map(str::to_owned)
                .collect()
        })
        .unwrap_or_default();
    Ok(snapshot)
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn rejects_injection_and_preserves_known_hosts() {
        for host in ["-oProxyCommand=bad", "user@host;id", "host\nnext"] {
            assert!(ssh_arguments(host, LINUX_HELPER).is_err());
        }
        let args = ssh_arguments("user@host", "/tmp/a'b").unwrap();
        assert!(args.contains(&"StrictHostKeyChecking=yes".into()));
        assert_eq!(args.last().unwrap(), "'/tmp/a'\\''b'");
        assert!(
            ssh_arguments("user@host", "C:/Program Files/TimeCard.exe")
                .unwrap()
                .last()
                .unwrap()
                .contains("-EncodedCommand")
        );
    }
    #[test]
    fn preserves_nanoseconds_and_does_not_invent_utc_or_offset() {
        let data = json!({"connected":true,"cards":[{"id":"42","name":"card"}],"service":"42","phc_seconds":"1796799999","phc_nanoseconds":123456789});
        let snapshot = convert_snapshot(&data, "42", "host").unwrap();
        assert_eq!(snapshot.raw_phc, "1796799999.123456789 (raw epoch)");
        assert!(snapshot.phc_utc_nanoseconds.is_none());
        assert!(snapshot.offset_nanoseconds.is_none());
        assert!(convert_snapshot(&data, "43", "host").is_err());
        let mut bad = data.clone();
        bad["phc_nanoseconds"] = json!(1_000_000_000_u64);
        assert!(convert_snapshot(&bad, "42", "host").is_err());
    }
}
