use base64::{engine::general_purpose::STANDARD, Engine};
use serde_json::{json, Value};
use sha2::{Digest, Sha256};
use std::{
    fs,
    io::{Read, Write},
    path::{Path, PathBuf},
    time::Duration,
};
static FILE_LOCK: std::sync::Mutex<()> = std::sync::Mutex::new(());
mod ram_trust;
pub fn dispatch(root: &Path, method: &str, a: &Value) -> Result<Option<Value>, String> {
    let _file_guard = if [
        "saveRun",
        "savedRuns",
        "readRun",
        "loadServoConfig",
        "saveServoConfig",
        "readRAMCache",
        "writeRAMCache",
        "clearRAMCache",
        "readRAMReceipts",
        "writeRAMReceipts",
    ]
    .contains(&method)
    {
        Some(
            FILE_LOCK
                .lock()
                .map_err(|_| "Protected storage unavailable")?,
        )
    } else {
        None
    };
    Ok(Some(match method {
        "uuid" => json!(uuid::Uuid::new_v4().to_string()),
        "ramVerifySignature" => json!(ram_trust::verify(a)),
        "sha256" => json!(hash(&decode(
            text(a, "bytesBase64")?,
            4 * 1024 * 1024 + 17408
        )?)),
        "fetch" => fetch(a)?,
        "loadServoConfig" | "saveServoConfig" | "readRAMCache" | "writeRAMCache"
        | "clearRAMCache" | "readRAMReceipts" | "writeRAMReceipts" => {
            private_setting(root, method, a)?
        }
        "saveRun" => {
            save(root, a)?;
            Value::Null
        }
        "savedRuns" => list(root)?,
        "exportFile" => {
            #[cfg(any(windows, target_os = "linux"))]
            {
                let name = text(a, "name")?;
                let content = text(a, "content")?;
                if name.len() > 128
                    || !name
                        .bytes()
                        .all(|b| b.is_ascii_alphanumeric() || b"-_.".contains(&b))
                    || !(name.ends_with(".json") || name.ends_with(".csv"))
                    || content.len() > 16 * 1024 * 1024
                {
                    return Err("Invalid timing export.".into());
                }
                let chosen = rfd::FileDialog::new()
                    .set_title("Export Time Stick data")
                    .set_file_name(name)
                    .save_file();
                if let Some(path) = chosen {
                    fs::write(path, content).map_err(|e| e.to_string())?;
                    json!(true)
                } else {
                    json!(false)
                }
            }
            #[cfg(not(any(windows, target_os = "linux")))]
            {
                return Err("Native file export is unavailable on this platform.".into());
            }
        }
        "readRun" => {
            let id = id(text(a, "id")?)?;
            let path = root.join("runs").join(format!("{id}.json"));
            let text = bounded_read(&path, 16 * 1024 * 1024)?;
            json!({"fileName":format!("timestick-{id}.json"),"json":text})
        }
        _ => return Ok(None),
    }))
}
fn private_setting(root: &Path, method: &str, a: &Value) -> Result<Value, String> {
    let (name, limit) = match method {
        "loadServoConfig" | "saveServoConfig" => ("servo.json", 4096),
        "readRAMReceipts" | "writeRAMReceipts" => ("ram-receipts.json", 64000),
        "readRAMCache" | "writeRAMCache" | "clearRAMCache" => ("ram-cache.json", 240000),
        _ => return Err("Unknown setting.".into()),
    };
    let path = root.join(name);
    if method == "clearRAMCache" {
        match fs::remove_file(path) {
            Ok(()) => (),
            Err(e) if e.kind() == std::io::ErrorKind::NotFound => (),
            Err(e) => return Err(e.to_string()),
        }
        return Ok(Value::Null);
    }
    if method.starts_with("read") || method == "loadServoConfig" {
        if !path.try_exists().map_err(|e| e.to_string())? {
            return Ok(Value::Null);
        }
        let text = bounded_read(&path, limit)?;
        return if method == "loadServoConfig" {
            serde_json::from_str(&text).map_err(|e| e.to_string())
        } else {
            Ok(Value::String(text))
        };
    }
    let content = if method == "saveServoConfig" {
        if !a["config"].is_object() {
            return Err("Invalid servo settings.".into());
        }
        a["config"].to_string()
    } else {
        text(a, "text")?.to_owned()
    };
    if content.len() as u64 > limit {
        return Err("Setting exceeds size limit.".into());
    }
    serde_json::from_str::<Value>(&content).map_err(|e| e.to_string())?;
    fs::create_dir_all(root).map_err(|e| e.to_string())?;
    let tmp = path.with_extension("tmp");
    let mut file = fs::File::create(&tmp).map_err(|e| e.to_string())?;
    file.write_all(content.as_bytes())
        .and_then(|_| file.sync_all())
        .map_err(|e| e.to_string())?;
    drop(file);
    fs::rename(tmp, path).map_err(|e| e.to_string())?;
    Ok(Value::Null)
}
fn text<'a>(a: &'a Value, key: &str) -> Result<&'a str, String> {
    a[key].as_str().ok_or(format!("Missing {key}"))
}
fn id(value: &str) -> Result<String, String> {
    uuid::Uuid::parse_str(value)
        .map(|v| v.to_string())
        .map_err(|_| "Invalid storage identity".into())
}
fn hash(b: &[u8]) -> String {
    format!("{:x}", Sha256::digest(b))
}
fn decode(value: &str, max: usize) -> Result<Vec<u8>, String> {
    if value.len() > max.div_ceil(3) * 4 {
        return Err("Data exceeds size limit".into());
    }
    let b = STANDARD.decode(value).map_err(|e| e.to_string())?;
    if b.len() > max || STANDARD.encode(&b) != value {
        return Err("Invalid encoded data".into());
    }
    Ok(b)
}
fn bounded_read(path: &Path, max: u64) -> Result<String, String> {
    let f = fs::File::open(path).map_err(|e| e.to_string())?;
    if f.metadata().map_err(|e| e.to_string())?.len() > max {
        return Err("Saved file exceeds size limit".into());
    }
    let mut text = String::new();
    f.take(max + 1)
        .read_to_string(&mut text)
        .map_err(|e| e.to_string())?;
    if text.len() as u64 > max {
        return Err("Saved file exceeds size limit".into());
    }
    Ok(text)
}
fn save(root: &Path, a: &Value) -> Result<(), String> {
    let id = id(text(a, "id")?)?;
    let text = text(a, "json")?;
    if text.len() > 16 * 1024 * 1024 {
        return Err("Run exceeds size limit".into());
    }
    let r: Value = serde_json::from_str(text).map_err(|e| e.to_string())?;
    if r["sessionID"].as_str() != Some(&id)
        || r["source"] != "hardware"
        || r["samples"].as_array().map(|v| v.len()).unwrap_or(12001) > 12000
    {
        return Err("Invalid run report".into());
    }
    let dir = root.join("runs");
    fs::create_dir_all(&dir).map_err(|e| e.to_string())?;
    let tmp = dir.join(format!("{id}.tmp"));
    let mut f = fs::File::create(&tmp).map_err(|e| e.to_string())?;
    f.write_all(text.as_bytes())
        .and_then(|_| f.sync_all())
        .map_err(|e| e.to_string())?;
    drop(f);
    fs::rename(&tmp, dir.join(format!("{id}.json"))).map_err(|e| e.to_string())?;
    let mut total = 0;
    for (index, file) in files(&dir)?.iter().enumerate() {
        total += fs::metadata(file).map_err(|e| e.to_string())?.len();
        if index >= 20 || total > 128 * 1024 * 1024 {
            fs::remove_file(file).map_err(|e| e.to_string())?;
        }
    }
    Ok(())
}
fn files(dir: &Path) -> Result<Vec<PathBuf>, String> {
    if !dir.exists() {
        return Ok(vec![]);
    }
    let mut f = fs::read_dir(dir)
        .map_err(|e| e.to_string())?
        .flatten()
        .map(|x| x.path())
        .filter(|x| x.extension().is_some_and(|e| e == "json"))
        .collect::<Vec<_>>();
    f.sort_by_key(|p| std::cmp::Reverse(fs::metadata(p).and_then(|m| m.modified()).ok()));
    Ok(f)
}
fn list(root: &Path) -> Result<Value, String> {
    let mut out = vec![];
    for file in files(&root.join("runs"))?.iter().take(20) {
        if let Ok(text) = bounded_read(file, 16 * 1024 * 1024) {
            if let Ok(r) = serde_json::from_str::<Value>(&text) {
                let count = r["samples"].as_array().map(|s| s.len()).unwrap_or(0);
                out.push(json!({"id":r["sessionID"],"startedAt":r["startedAt"],"sampleCount":count,"uniqueExchanges":r["uniqueExchanges"],"deviceMAC":r.get("deviceMAC").or_else(||r["samples"].get(0).and_then(|s|s.get("mac"))),"firmwareRole":r["firmwareRole"],"bytes":text.len()}));
            }
        }
    }
    Ok(json!(out))
}
fn fetch(a: &Value) -> Result<Value, String> {
    let address = text(a, "url")?;
    let url = reqwest::Url::parse(address).map_err(|e| e.to_string())?;
    let kind = text(a, "kind")?;
    if address.len() > 1024
        || url.scheme() != "https"
        || url.host_str() != Some("api.ispcs.app")
        || !url.username().is_empty()
        || url.password().is_some()
        || url.fragment().is_some()
        || url.port_or_known_default() != Some(443)
        || !url.path().starts_with("/v1/timestick/firmware/")
        || !url
            .path()
            .bytes()
            .all(|c| c.is_ascii_alphanumeric() || b"/-_".contains(&c))
    {
        return Err("Invalid firmware service address".into());
    }
    let limit = match kind {
        "catalog" => 1024 * 1024,
        "package" => 4 * 1024 * 1024 + 17408,
        _ => return Err("Invalid download kind".into()),
    };
    let client = reqwest::blocking::Client::builder()
        .redirect(reqwest::redirect::Policy::none())
        .timeout(Duration::from_secs(120))
        .connect_timeout(Duration::from_secs(30))
        .build()
        .map_err(|e| e.to_string())?;
    let response = client.get(url).send().map_err(|e| e.to_string())?;
    if response.status() != 200 || response.content_length().is_some_and(|v| v > limit) {
        return Err("Firmware download rejected".into());
    }
    let mut b = vec![];
    response
        .take(limit + 1)
        .read_to_end(&mut b)
        .map_err(|e| e.to_string())?;
    if b.is_empty() || b.len() as u64 > limit {
        return Err("Firmware download size invalid".into());
    }
    Ok(json!({"bytesBase64":STANDARD.encode(&b),"size":b.len(),"sha256":hash(&b)}))
}
