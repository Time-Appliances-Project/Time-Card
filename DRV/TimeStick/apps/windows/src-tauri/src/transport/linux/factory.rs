use serde_json::{json, Value};
use std::{
    io::{BufRead, BufReader},
    process::{Command, Stdio},
    sync::{Arc, Mutex},
};
#[derive(Default)]
pub struct Factory {
    state: Arc<Mutex<Option<Value>>>,
}
fn helper() -> Result<Command, String> {
    let path = std::env::current_exe()
        .map_err(|e| e.to_string())?
        .with_file_name("TimeStick-Factory");
    if !path.is_file() {
        return Err("Factory helper missing. Reinstall Time Card Studio.".into());
    }
    let c = Command::new(path);
    Ok(c)
}
impl Factory {
    pub fn busy(&self) -> bool {
        self.state
            .lock()
            .map(|v| {
                v.as_ref()
                    .and_then(|x| x["busy"].as_bool())
                    .unwrap_or(false)
            })
            .unwrap_or(true)
    }
    pub fn status(&self) -> Result<Value, String> {
        Ok(self
            .state
            .lock()
            .map_err(|_| "Factory state unavailable")?
            .clone()
            .unwrap_or(json!({"state":"idle","message":"","progress":0,"busy":false})))
    }
    pub fn devices(&self) -> Result<Value, String> {
        let out = helper()?
            .arg("devices")
            .output()
            .map_err(|e| e.to_string())?;
        if !out.status.success() {
            return Err("Cannot enumerate factory devices.".into());
        }
        serde_json::from_slice(&out.stdout).map_err(|_| "Invalid device list.".into())
    }
    pub fn start(&mut self, id: &str) -> Result<Value, String> {
        if self.busy() {
            return Err("Factory setup is already running.".into());
        }
        let valid = id.split_once('@').is_some_and(|(serial, bus)| {
            matches!(serial.len(), 8 | 14)
                && serial.bytes().all(|b| b.is_ascii_hexdigit())
                && bus.len() <= 32
                && bus.split_once('-').is_some_and(|(root, ports)| {
                    let part = |p: &str| {
                        !p.is_empty()
                            && p.len() <= 4
                            && p.bytes().all(|b| b.is_ascii_digit())
                            && !p.starts_with('0')
                    };
                    part(root) && ports.split('.').count() <= 7 && ports.split('.').all(part)
                })
        });
        if !valid && super::startup_request(id).is_none() {
            return Err("Invalid device selection.".into());
        }
        let mut child = helper()?
            .args(super::startup_request(id).unwrap_or(["install", id]))
            .stdout(Stdio::piped())
            .spawn()
            .map_err(|e| e.to_string())?;
        let out = child.stdout.take().ok_or("Factory progress unavailable")?;
        let initial = json!({"state":"starting","busy":true,"progress":0,"message":"Checking the selected Time Stick..."});
        *self.state.lock().map_err(|_| "Factory state unavailable")? = Some(initial.clone());
        let state = self.state.clone();
        std::thread::spawn(move || {
            let mut final_value = None;
            for l in BufReader::new(out).lines().map_while(Result::ok) {
                if let Ok(v) = serde_json::from_str::<Value>(&l) {
                    if v["busy"] == false {
                        final_value = Some(v)
                    } else if let Ok(mut s) = state.lock() {
                        *s = Some(v)
                    }
                }
            }
            let ok = child.wait().is_ok_and(|s| s.success());
            let fallback = json!({"state":"stopped","busy":false,"progress":0,"message":"Factory helper stopped. Inspect the per-device receipt before retrying."});
            let value = final_value
                .filter(|v| ok || v["state"] == "stopped")
                .unwrap_or(fallback);
            if let Ok(mut s) = state.lock() {
                *s = Some(value)
            }
        });
        Ok(initial)
    }
}
