use serde_json::{json, Value};
use std::{
    io::{BufRead, BufReader, Read, Write},
    os::unix::net::UnixStream,
    path::PathBuf,
    time::Duration,
};

pub fn dispatch(method: &str, args: &Value) -> Result<Value, String> {
    let common = std::env::var_os("SNAP_COMMON")
        .map(PathBuf::from)
        .unwrap_or_else(|| "/run/timecard-stick".into());
    let mut stream = UnixStream::connect(common.join("timenic.sock")).map_err(|e| {
        format!("TimeNIC service is inaccessible. Check the service and its access settings. ({e})")
    })?;
    let timeout = Some(Duration::from_secs(3));
    stream
        .set_read_timeout(timeout)
        .map_err(|e| e.to_string())?;
    stream
        .set_write_timeout(timeout)
        .map_err(|e| e.to_string())?;
    writeln!(stream, "{}", json!({"method":method,"args":args})).map_err(|e| e.to_string())?;
    let mut line = String::new();
    BufReader::new(stream.take(65_536))
        .read_line(&mut line)
        .map_err(|e| e.to_string())?;
    if !line.ends_with('\n') {
        return Err("Incomplete TimeNIC response.".into());
    }
    let response: Value = serde_json::from_str(&line).map_err(|e| e.to_string())?;
    match response["error"].as_str() {
        Some(error) => Err(error.into()),
        None => Ok(response["value"].clone()),
    }
}
