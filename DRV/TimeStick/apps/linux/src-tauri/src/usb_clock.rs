//! A local, read-only clock service for the confined desktop application.
mod host_frame;
use serde_json::{json, Value};
use std::{
    fs,
    io::{BufRead, BufReader, Read, Write},
    os::unix::{fs::PermissionsExt, net::UnixListener},
    path::PathBuf,
};

fn main() -> Result<(), Box<dyn std::error::Error>> {
    let common = std::env::var_os("SNAP_COMMON").ok_or("Run the clock service through Snap.")?;
    let socket = PathBuf::from(common).join("host-ptm.sock");
    if std::env::args().nth(1).as_deref() == Some("--status") {
        return status(&socket);
    }
    // Snap serializes daemon instances. Never unlink an unexpected file.
    if let Ok(metadata) = fs::symlink_metadata(&socket) {
        use std::os::unix::fs::FileTypeExt;
        if !metadata.file_type().is_socket() {
            return Err("Clock socket path is occupied.".into());
        }
        if std::os::unix::net::UnixStream::connect(&socket).is_ok() {
            return Err("Clock service is already running.".into());
        }
        fs::remove_file(&socket)?;
    }
    let listener = UnixListener::bind(&socket)?;
    fs::set_permissions(&socket, fs::Permissions::from_mode(0o666))?;
    let generation = crc32fast::hash(uuid::Uuid::new_v4().as_bytes());
    for stream in listener.incoming() {
        let Ok(mut stream) = stream else {
            continue;
        };
        let _ = stream.set_read_timeout(Some(host_frame::timeout()));
        let _ = stream.set_write_timeout(Some(host_frame::timeout()));
        let result = (|| -> Result<Value, String> {
            let mut line = String::new();
            BufReader::new((&mut stream).take(256))
                .read_line(&mut line)
                .map_err(|_| "Clock request timed out")?;
            if !line.ends_with('\n') || line.len() >= 256 {
                return Err("Invalid clock request".into());
            }
            let input: Value = serde_json::from_str(&line).map_err(|_| "Invalid clock request")?;
            host_frame::observe(
                input["container"].as_str().ok_or("Missing USB selection")?,
                generation,
            )
        })();
        let reply = match result {
            Ok(value) => json!({"value":value}),
            Err(error) => json!({"error":error}),
        };
        let _ = writeln!(stream, "{reply}");
    }
    Ok(())
}

fn status(socket: &std::path::Path) -> Result<(), Box<dyn std::error::Error>> {
    let mut count = 0;
    for entry in fs::read_dir("/sys/bus/usb/devices")?.flatten() {
        let path = entry.path();
        let attr = |name: &str| {
            fs::read_to_string(path.join(name))
                .unwrap_or_default()
                .trim()
                .to_owned()
        };
        if attr("idVendor") != "0b95"
            || attr("idProduct") != "1790"
            || !matches!(attr("bcdDevice").as_str(), "0581" | "0500")
        {
            continue;
        }
        let port = entry.file_name().to_string_lossy().into_owned();
        let serial = attr("serial");
        if !matches!(serial.len(), 8 | 14) || !serial.bytes().all(|b| b.is_ascii_hexdigit()) {
            continue;
        }
        let id = format!("{serial}@{port}");
        let mut stream = std::os::unix::net::UnixStream::connect(socket)?;
        stream.set_read_timeout(Some(std::time::Duration::from_secs(1)))?;
        writeln!(stream, "{}", json!({"container":id}))?;
        let mut line = String::new();
        BufReader::new(stream.take(2048)).read_line(&mut line)?;
        let result: Value = serde_json::from_str(&line)?;
        println!(
            "{}",
            json!({"container":id, "speedMbps":attr("speed"),
            "mode":if attr("bcdDevice")=="0581" {"Ethernet"} else {"Timing"},
            "driverReady":result["value"]["driver"]=="timestick-ptm-v1", "clock":result})
        );
        count += 1;
    }
    if count == 0 {
        println!("No Time Stick V3 USB candidates found.");
    }
    Ok(())
}
