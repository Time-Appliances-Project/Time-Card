//! Native NCM owns both bulk endpoints. Only the dedicated V3 USB revision
//! advertises the local handoff, so never send UDP discovery out that cable.
use super::{Identity, Interface};
use std::{
    fs::{self, File, OpenOptions},
    os::fd::AsRawFd,
    path::Path,
};

extern "C" {
    fn ispcs_ncm_control(fd: libc::c_int, data: *mut u8, write_timing: libc::c_int) -> libc::c_int;
}

pub(super) struct Control {
    file: File,
    packet: [u8; 32],
    pub(super) identity: Identity,
}

fn read(dir: &Path, name: &str) -> String {
    fs::read_to_string(dir.join(name))
        .unwrap_or_default()
        .trim()
        .to_owned()
}

fn validate(data: &[u8; 32], serial: &str, net_mac: &str) -> Result<Identity, String> {
    let mac: [u8; 6] = data[4..10].try_into().unwrap();
    let id = Identity {
        mac,
        serial: serial.to_owned(),
    };
    if &data[..4] != b"TSH1"
        || &data[20..24] != b"NCM2"
        || data[18..20] != [1, 0]
        || mac == [0; 6]
        || mac[0] & 1 != 0
        || id.address() != net_mac
        || !serial.bytes().all(|b| b.is_ascii_hexdigit())
        || serial.as_bytes() != &data[10..18]
    {
        return Err("The native Ethernet control identity or readiness check failed.".into());
    }
    Ok(id)
}

impl Control {
    fn open(net: &Path, usb: &Path) -> Result<Self, String> {
        let number = |field: &str| {
            read(usb, field)
                .parse::<u16>()
                .ok()
                .filter(|n| (1..=999).contains(n))
                .ok_or("USB device changed.")
        };
        let bus = number("busnum")?;
        let dev = number("devnum")?;
        let file = OpenOptions::new()
            .read(true)
            .write(true)
            .open(format!("/dev/bus/usb/{bus:03}/{dev:03}"))
            .map_err(|_| "Time Card Studio needs USB access to this Time Stick to switch to Timing.")?;
        let mut packet = [0u8; 32];
        // The USB file pins the device until the one addressed write returns.
        if unsafe { ispcs_ncm_control(file.as_raw_fd(), packet.as_mut_ptr(), 0) } != 24
            || number("devnum")? != dev
            || number("busnum")? != bus
        {
            return Err("Time Stick USB identity read failed.".into());
        }
        let identity = validate(&packet, &read(usb, "serial"), &read(net, "address"))?;
        Ok(Self {
            file,
            packet,
            identity,
        })
    }
    pub(super) fn reset(mut self) -> Result<(), String> {
        self.packet[24..].copy_from_slice(b"TIMING01");
        if unsafe { ispcs_ncm_control(self.file.as_raw_fd(), self.packet.as_mut_ptr(), 1) } != 32 {
            return Err("Time Stick did not acknowledge the USB Timing request.".into());
        }
        Ok(())
    }
}

pub(super) fn port(name: &str) -> Option<std::path::PathBuf> {
    let net = Path::new("/sys/class/net").join(name);
    let port = net.join("device").canonicalize().ok()?;
    let usb = port.parent()?;
    if read(usb, "idVendor") != "0b95"
        || read(usb, "idProduct") != "1790"
        || read(usb, "bcdDevice") != "0581"
        || read(usb, "bConfigurationValue") != "2"
        || port.join("driver").canonicalize().ok()?.file_name()? != "cdc_ncm"
    {
        return None;
    }
    Some(usb.to_path_buf())
}
pub(super) fn probe(interface: &Interface) -> Result<Control, String> {
    let usb = port(&interface.name).ok_or("The USB Time Stick has changed.")?;
    let net = Path::new("/sys/class/net").join(&interface.name);
    if read(&net, "ifindex").parse::<u32>().ok() != Some(interface.index) {
        return Err("USB network interface changed.".into());
    }
    Control::open(&net, &usb)
}
#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn exact_identity_only() {
        let mut data = [0u8; 32];
        data[..24].copy_from_slice(b"TSH1\x02\x01\x02\x03\x04\x0500001234\x01\x00NCM2");
        let check = |d: &[u8; 32]| validate(d, "00001234", "02:01:02:03:04:05").is_ok();
        assert!(check(&data));
        for i in 0..24 {
            let mut altered = data;
            altered[i] ^= 1;
            assert!(!check(&altered));
        }
    }
}
