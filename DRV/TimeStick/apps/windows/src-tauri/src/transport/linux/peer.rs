use serde_json::{json, Value};
use std::{collections::BTreeMap, ffi::CStr, fs};

pub fn adapters() -> Result<Value, String> {
    let mut addresses = BTreeMap::<String, String>::new();
    let mut list = std::ptr::null_mut();
    if unsafe { libc::getifaddrs(&mut list) } != 0 {
        return Err("Cannot enumerate network interfaces.".into());
    }
    let mut entry = list;
    while !entry.is_null() {
        let a = unsafe { &*entry };
        if !a.ifa_addr.is_null() && unsafe { (*a.ifa_addr).sa_family as i32 } == libc::AF_INET {
            let name = unsafe { CStr::from_ptr(a.ifa_name) }
                .to_string_lossy()
                .into_owned();
            let ip = unsafe { &*(a.ifa_addr as *const libc::sockaddr_in) };
            addresses.insert(
                name,
                std::net::Ipv4Addr::from(ip.sin_addr.s_addr.to_ne_bytes()).to_string(),
            );
        }
        entry = a.ifa_next;
    }
    unsafe {
        libc::freeifaddrs(list);
    }
    let routes = fs::read_to_string("/proc/net/route").unwrap_or_default();
    let default_ports: Vec<_> = routes
        .lines()
        .skip(1)
        .filter_map(|line| {
            let fields: Vec<_> = line.split_whitespace().collect();
            (fields.len() > 3 && fields[1] == "00000000").then(|| fields[0].to_owned())
        })
        .collect();
    let mut rows = vec![];
    for entry in fs::read_dir("/sys/class/net")
        .map_err(|e| e.to_string())?
        .flatten()
    {
        let path = entry.path();
        if !path.join("device").exists() || path.join("wireless").exists() {
            continue;
        }
        let name = entry.file_name().to_string_lossy().into_owned();
        let read = |key: &str| {
            fs::read_to_string(path.join(key))
                .unwrap_or_default()
                .trim()
                .to_owned()
        };
        if read("type") != "1" {
            continue;
        }
        rows.push(
            json!({"index":read("ifindex").parse::<u32>().unwrap_or(0),"id":name,
            "up":read("operstate")=="up","gateway":default_ports.contains(&name),
            "ipv4":addresses.get(&name).cloned().unwrap_or_default(),"name":name}),
        );
    }
    Ok(Value::Array(rows))
}

// The Linux app supports a second physical TimeStick or an independently
// configured LinuxPTP peer. The Windows-only cable helper is not exposed in UI.
#[derive(Default)]
pub struct Peer;
impl Peer {
    pub fn stop(&mut self) {}
    pub fn status(&mut self) -> Result<Value, String> {
        Ok(
            json!({"active":false,"message":"Use a second Time Stick or a LinuxPTP peer on the test link."}),
        )
    }
    pub fn start(&mut self, _a: &Value) -> Result<Value, String> {
        Err("The built-in Windows Ethernet peer is unavailable on Linux. Use a second Time Stick or LinuxPTP.".into())
    }
}
