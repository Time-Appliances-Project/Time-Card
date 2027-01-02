use serde_json::Value;

#[cfg(target_os = "linux")]
#[path = "nic/linux.rs"]
mod platform;
#[cfg(windows)]
#[path = "nic/windows.rs"]
mod platform;

pub fn dispatch(method: &str, args: &Value) -> Result<Value, String> {
    platform::dispatch(method, args)
}
