use serde_json::{json, Value};
use std::{fs, io::{BufRead, BufReader, Read, Write}, os::unix::net::UnixStream, path::PathBuf, process::Command, sync::Mutex, time::Duration};

// The service can only read the selected controller's clock. Device link
// calibration is checked independently before the shared clock fit uses PTM.
pub struct Tracker { container: String, attachment: String, generation: Mutex<Option<u64>> }
impl Tracker {
    pub fn open(container: &str) -> Result<Self, String> {
        let (serial, port) = container.split_once('@').ok_or("Invalid USB selection")?;
        if !matches!(serial.len(), 8 | 14) || !serial.bytes().all(|b| b.is_ascii_hexdigit()) || port.len() > 40 ||
            !port.bytes().all(|b| b.is_ascii_digit() || b == b'-' || b == b'.') {
            return Err("Invalid USB selection".into());
        }
        let root = PathBuf::from("/sys/bus/usb/devices").join(port);
        if fs::read_to_string(root.join("serial")).map_err(|_| "Time Stick is absent")?.trim() != serial {
            return Err("Time Stick identity changed.".into());
        }
        let attachment = fs::read_to_string(root.join("devnum")).map_err(|_| "Time Stick is absent")?.trim().to_owned();
        let tracker=Self { container:container.into(), attachment, generation:Mutex::new(None) };
        let initial=tracker.observe()?;
        // The signed driver has already verified this attachment's UPT1
        // calibration. A second SET_FEATURE would invalidate that measurement.
        if initial["driver"].as_str()==Some("timestick-ptm-v1") {
            return Ok(tracker);
        }
        if initial["gen1Setting"].as_str()!=Some("0021d07c") {
            return Err("USB Gen1 PTM is disabled on this controller. MIDI clock synchronization remains available.".into());
        }
        let helper=std::env::current_exe().map_err(|e|e.to_string())?.with_file_name("TimeStick-Factory");
        let out=Command::new(helper).args(["prepare-ptm",container]).output()
            .map_err(|_|"USB link calibration helper is unavailable. Reinstall Time Card Studio.")?;
        let reply:Value=serde_json::from_slice(&out.stdout).map_err(|_|"USB link calibration returned an invalid response.")?;
        if !out.status.success() || reply["linkCalibrationRequested"]!=true || reply["serial"].as_str()!=Some(serial) {
            return Err(reply["message"].as_str().unwrap_or("USB link calibration requires raw-usb permission and access to the selected stick.").to_owned());
        }
        // Recheck the attachment after the setup request. Later samples retain
        // the same freshness and generation checks and never reuse this frame.
        tracker.observe()?;
        Ok(tracker)
    }
    pub fn observe(&self) -> Result<Value, String> {
        let common = std::env::var_os("SNAP_COMMON").map(PathBuf::from).unwrap_or_else(|| "/var/snap/time-card-studio/common".into());
        let mut socket = UnixStream::connect(common.join("host-ptm.sock"))
            .map_err(|_| "The Time Card Studio USB clock service is unavailable. MIDI clock synchronization remains available.")?;
        socket.set_read_timeout(Some(Duration::from_millis(150))).map_err(|e| e.to_string())?;
        socket.set_write_timeout(Some(Duration::from_millis(150))).map_err(|e| e.to_string())?;
        let before = super::clock::now();
        writeln!(socket, "{}", json!({"container":self.container})).map_err(|e| e.to_string())?;
        let mut line = String::new();
        BufReader::new(socket.take(2048)).read_line(&mut line).map_err(|_| "USB clock service timed out")?;
        let after = super::clock::now();
        if !line.ends_with('\n') || line.len() >= 2048 { return Err("Invalid USB clock observation.".into()); }
        let reply: Value = serde_json::from_str(&line).map_err(|_| "Invalid USB clock observation")?;
        if let Some(error) = reply["error"].as_str() { return Err(error.to_owned()); }
        let v = &reply["value"];
        let number = |key: &str| v[key].as_str().and_then(|s| s.parse::<u64>().ok()).ok_or("Invalid USB clock timestamp");
        let reference = number("reference")?;
        let observed = number("observed")?;
        let generation = v["generation"].as_u64().ok_or("Missing USB clock generation")?;
        if v["container"].as_str() != Some(&self.container) || v["attachment"].as_str() != Some(&self.attachment) ||
            !v["frame"].as_u64().is_some_and(|n| n < 16384) ||
            !v["uncertainty"].as_u64().is_some_and(|n| (125_000..=250_000).contains(&n)) ||
            reference < before || reference > observed || observed > after || after - before > 50_000_000 {
            return Err("USB clock identity or timestamp freshness check failed.".into());
        }
        let mut previous = self.generation.lock().map_err(|_| "USB clock state is unavailable")?;
        if previous.is_some_and(|old| old != generation) { return Err("USB clock service or attachment restarted.".into()); }
        *previous = Some(generation);
        Ok(v.clone())
    }
}
