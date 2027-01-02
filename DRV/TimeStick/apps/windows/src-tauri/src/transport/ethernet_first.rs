#[cfg(target_os = "linux")]
#[path = "linux/ncm_control.rs"]
mod native;

use serde_json::{json, Value};
use std::{
    net::{Ipv4Addr, SocketAddrV4, UdpSocket},
    time::{Duration, Instant},
};

const REMOTE: SocketAddrV4 = SocketAddrV4::new(Ipv4Addr::new(169, 254, 100, 1), 50802);
const WAIT: Duration = Duration::from_millis(1500);

struct Interface {
    name: String,
    index: u32,
    address: Ipv4Addr,
}

struct Identity {
    mac: [u8; 6],
    serial: String,
}

impl Identity {
    fn address(&self) -> String {
        self.mac
            .iter()
            .map(|b| format!("{b:02x}"))
            .collect::<Vec<_>>()
            .join(":")
    }
}

fn interfaces() -> Result<Vec<Interface>, String> {
    let rows = super::peer::adapters()?;
    let mut result = Vec::new();
    for row in rows.as_array().ok_or("No Ethernet adapter inventory.")? {
        if row["gateway"] != false {
            continue;
        }
        let Some(name) = row["name"].as_str() else {
            continue;
        };
        let Some(index) = row["index"].as_u64().and_then(|i| u32::try_from(i).ok()) else {
            continue;
        };
        #[cfg(target_os = "linux")]
        if index != 0 && native::port(name).is_some() {
            // No socket, DHCP lease or carrier is needed on the control path.
            result.push(Interface {
                name: name.to_owned(),
                index,
                address: Ipv4Addr::UNSPECIFIED,
            });
            continue;
        }
        if row["up"] != true {
            continue;
        }
        let Some(address) = row["ipv4"]
            .as_str()
            .and_then(|addr| addr.parse::<Ipv4Addr>().ok())
        else {
            continue;
        };
        if index != 0 && address.is_link_local() && address != *REMOTE.ip() {
            result.push(Interface {
                name: name.to_owned(),
                index,
                address,
            });
        }
    }
    Ok(result)
}

#[cfg(target_os = "linux")]
fn bind_interface(socket: &UdpSocket, interface: &Interface) -> std::io::Result<()> {
    use std::{ffi::CString, os::fd::AsRawFd};
    let name = CString::new(interface.name.as_bytes()).map_err(|_| {
        std::io::Error::new(std::io::ErrorKind::InvalidInput, "Invalid interface name")
    })?;
    if unsafe { libc::if_nametoindex(name.as_ptr()) } != interface.index {
        return Err(std::io::Error::new(
            std::io::ErrorKind::NotFound,
            "Ethernet interface changed",
        ));
    }
    let result = unsafe {
        libc::setsockopt(
            socket.as_raw_fd(),
            libc::SOL_SOCKET,
            libc::SO_BINDTODEVICE,
            name.as_ptr().cast(),
            name.as_bytes_with_nul().len() as libc::socklen_t,
        )
    };
    if result == 0 {
        Ok(())
    } else {
        Err(std::io::Error::last_os_error())
    }
}

#[cfg(windows)]
fn bind_interface(socket: &UdpSocket, interface: &Interface) -> std::io::Result<()> {
    use std::os::windows::io::AsRawSocket;
    #[link(name = "ws2_32")]
    extern "system" {
        fn setsockopt(socket: usize, level: i32, option: i32, value: *const u8, length: i32)
            -> i32;
        fn WSAGetLastError() -> i32;
    }
    // Winsock IP_UNICAST_IF takes the interface index in network byte order.
    let index = interface.index.to_be_bytes();
    let result = unsafe { setsockopt(socket.as_raw_socket() as usize, 0, 31, index.as_ptr(), 4) };
    if result == 0 {
        Ok(())
    } else {
        Err(std::io::Error::from_raw_os_error(unsafe {
            WSAGetLastError()
        }))
    }
}

fn socket(interface: &Interface) -> std::io::Result<UdpSocket> {
    if !interface.address.is_link_local() {
        return Err(std::io::Error::other("USB control interface changed."));
    }
    let socket = UdpSocket::bind(SocketAddrV4::new(interface.address, 0))?;
    bind_interface(&socket, interface)?;
    socket.connect(REMOTE)?;
    socket.set_write_timeout(Some(WAIT))?;
    Ok(socket)
}

fn nonce() -> u32 {
    u32::from_le_bytes(uuid::Uuid::new_v4().as_bytes()[..4].try_into().unwrap()).max(1)
}

fn header(op: u8, reply: bool, nonce: u32, sequence: u32, len: u16) -> [u8; 20] {
    let mut b = [0; 20];
    b[..8].copy_from_slice(&[b'T', b'S', b'N', b'1', 1, op, u8::from(reply), 0]);
    b[8..12].copy_from_slice(&nonce.to_le_bytes());
    b[12..16].copy_from_slice(&sequence.to_le_bytes());
    b[16..18].copy_from_slice(&len.to_le_bytes());
    b
}

fn exchange(
    socket: &UdpSocket,
    op: u8,
    nonce: u32,
    sequence: u32,
    body: &[u8],
    len: usize,
) -> Result<Vec<u8>, String> {
    let mut request = header(op, false, nonce, sequence, body.len() as u16).to_vec();
    request.extend_from_slice(body);
    request.extend_from_slice(&crc32fast::hash(&request).to_le_bytes());
    socket.send(&request).map_err(|err| err.to_string())?;
    let expected = header(op, true, nonce, sequence, len as u16);
    let deadline = Instant::now() + WAIT;
    let mut bytes = [0u8; 512];
    loop {
        let left = deadline.saturating_duration_since(Instant::now());
        if left.is_zero() {
            return Err("USB Ethernet Time Stick did not acknowledge the request.".into());
        }
        socket
            .set_read_timeout(Some(left))
            .map_err(|err| err.to_string())?;
        let received = socket.recv(&mut bytes).map_err(|err| err.to_string())?;
        if received == len + 24
            && bytes[..20] == expected
            && bytes[received - 4..received]
                == crc32fast::hash(&bytes[..received - 4]).to_le_bytes()
        {
            return Ok(bytes[20..received - 4].to_vec());
        }
    }
}

fn identity(socket: &UdpSocket) -> Result<Identity, String> {
    let b = exchange(socket, 3, nonce(), 1, &[], 40)?;
    let mac: [u8; 6] = b[2..8].try_into().unwrap();
    let serial = &b[8..];
    let end = serial
        .iter()
        .position(|c| *c == 0)
        .ok_or("Missing Time Stick serial terminator.")?;
    if b[..2] != [1, 1]
        || mac[0] & 1 != 0
        || mac == [0; 6]
        || end == 0
        || serial[end..].iter().any(|c| *c != 0)
        || !serial[..end]
            .iter()
            .all(|c| c.is_ascii_alphanumeric() || b"-._".contains(c))
    {
        return Err("Invalid Ethernet-first Time Stick identity.".into());
    }
    Ok(Identity {
        mac,
        serial: String::from_utf8_lossy(&serial[..end]).into_owned(),
    })
}

pub fn targets() -> Result<Value, String> {
    let mut result = Vec::new();
    #[cfg(target_os = "linux")]
    let mut usb_error = None;
    for interface in interfaces()? {
        #[cfg(target_os = "linux")]
        if interface.address.is_unspecified() {
            match native::probe(&interface) {
                Ok(control) => result.push(json!({"serial":control.identity.serial,
                    "deviceMAC":control.identity.address(), "interfaceName":interface.name,
                    "localIPv4":interface.address.to_string()})),
                Err(e) => usb_error = Some(e),
            }
            continue;
        }
        if let Ok(device) = socket(&interface)
            .map_err(|e| e.to_string())
            .and_then(|s| identity(&s))
        {
            result.push(json!({"serial":device.serial,"deviceMAC":device.address(),
                "interfaceName":interface.name,"localIPv4":interface.address.to_string()}));
        }
    }
    #[cfg(target_os = "linux")]
    if result.is_empty() {
        if let Some(error) = usb_error {
            return Err(error);
        }
    }
    Ok(Value::Array(result))
}

pub fn reset(args: &Value) -> Result<Value, String> {
    let name = args["interfaceName"]
        .as_str()
        .ok_or("Missing Ethernet interface")?;
    let address = args["localIPv4"]
        .as_str()
        .and_then(|a| a.parse::<Ipv4Addr>().ok())
        .ok_or("Missing local address")?;
    let interface = interfaces()?
        .into_iter()
        .find(|i| i.name == name && i.address == address)
        .ok_or("The selected USB Ethernet interface is no longer available.")?;
    #[cfg(target_os = "linux")]
    if interface.address.is_unspecified() {
        let control = native::probe(&interface)?;
        if args["serial"] != control.identity.serial
            || args["deviceMAC"] != control.identity.address()
        {
            return Err("The selected USB Time Stick changed.".into());
        }
        control.reset()?;
        return Ok(Value::Null);
    }
    let socket = socket(&interface).map_err(|e| e.to_string())?;
    let device = identity(&socket)?;
    if args["serial"] != device.serial || args["deviceMAC"] != device.address() {
        return Err("The selected Ethernet Time Stick changed.".into());
    }
    let owner = nonce();
    for (sequence, op) in [(1u32, 1), (2u32, 5)] {
        let mut b = [0u8; 22];
        b[..4].copy_from_slice(&owner.to_le_bytes());
        b[4..8].copy_from_slice(&sequence.to_le_bytes());
        b[8..12].copy_from_slice(&[op, 1, 43, 0]);
        b[16..22].copy_from_slice(&device.mac);
        let result = exchange(&socket, 1, owner, sequence, &b, 32)?;
        if result[..9] != b[..9]
            || result[9] != 0
            || result[22..28] != device.mac
            || result[28..] != [43, 128, 1, 0]
        {
            return Err("Time Stick refused the Ethernet-to-MIDI handoff.".into());
        }
    }
    Ok(Value::Null)
}
