use serde_json::{json, Value};
use std::{
    os::windows::process::CommandExt,
    process::{Child, Command, Stdio},
};

fn executable() -> Result<Command, String> {
    let mut path = std::env::current_exe().map_err(|e| e.to_string())?;
    path.set_file_name("TimeStick-Ethernet-Peer.exe");
    if !path.is_file() {
        return Err("Install the Ethernet peer beside timecard-stick.exe.".into());
    }
    let mut cmd = Command::new(path);
    cmd.creation_flags(0x08000000); // CREATE_NO_WINDOW
    Ok(cmd)
}

pub fn adapters() -> Result<Value, String> {
    let result = executable()?
        .arg("--list")
        .output()
        .map_err(|e| e.to_string())?;
    if !result.status.success() {
        return Err(String::from_utf8_lossy(&result.stderr).trim().to_owned());
    }
    let mut list = Vec::new();
    for line in String::from_utf8_lossy(&result.stdout).lines() {
        let fields: Vec<_> = line.splitn(6, '\t').collect();
        if fields.len() != 6 || uuid::Uuid::parse_str(fields[1]).is_err() {
            return Err("Invalid Ethernet adapter description.".into());
        }
        list.push(
            json!({"index": fields[0].parse::<u32>().map_err(|_| "Invalid interface index")?,
            "id":fields[1], "up":fields[2]=="1", "gateway":fields[3]=="1",
            "ipv4":fields[4], "name":fields[5]}),
        );
    }
    Ok(Value::Array(list))
}

#[derive(Default)]
pub struct Peer {
    child: Option<Child>,
    last: String,
}
impl Peer {
    pub fn stop(&mut self) {
        if let Some(mut ch) = self.child.take() {
            let _ = ch.kill();
            let _ = ch.wait();
            self.last = "Ethernet peer stopped.".into();
        }
    }
    pub fn status(&mut self) -> Result<Value, String> {
        if let Some(ch) = self.child.as_mut() {
            if ch.try_wait().map_err(|e| e.to_string())?.is_some() {
                let finished = self
                    .child
                    .take()
                    .unwrap()
                    .wait_with_output()
                    .map_err(|e| e.to_string())?;
                self.last = format!(
                    "{} {}",
                    String::from_utf8_lossy(&finished.stdout).trim(),
                    String::from_utf8_lossy(&finished.stderr).trim()
                )
                .trim()
                .to_owned();
                if self.last.is_empty() {
                    self.last = format!("Ethernet peer exited with {}.", finished.status);
                }
            }
        }
        Ok(json!({"active":self.child.is_some(), "message":self.last}))
    }
    pub fn start(&mut self, args: &Value) -> Result<Value, String> {
        self.status()?;
        if self.child.is_some() {
            return Err("An Ethernet peer is already running.".into());
        }
        let id = args["id"]
            .as_str()
            .ok_or("Choose the Ethernet cable port.")?;
        uuid::Uuid::parse_str(id).map_err(|_| "Invalid Ethernet adapter ID")?;
        let role = args["role"]
            .as_str()
            .filter(|r| matches!(*r, "follower" | "grandmaster"))
            .ok_or("Invalid TimeStick role")?;
        let ch = executable()?
            .args(["--adapter", id, "--stick-role", role])
            .stdin(Stdio::null())
            .stdout(Stdio::piped())
            .stderr(Stdio::piped())
            .spawn()
            .map_err(|e| e.to_string())?;
        self.child = Some(ch);
        self.last = "Waiting for the cable link or exchanging PTP for 60 seconds.".into();
        self.status()
    }
}
impl Drop for Peer {
    fn drop(&mut self) {
        self.stop();
    }
}
