//! Read-only xHCI microframe observation. No controller registers are written.
use serde_json::{json, Value};
use std::{fs, os::fd::AsRawFd, path::Path, time::Duration};

pub fn monotonic() -> u64 {
    let mut t = libc::timespec {
        tv_sec: 0,
        tv_nsec: 0,
    };
    assert_eq!(
        unsafe { libc::clock_gettime(libc::CLOCK_MONOTONIC, &mut t) },
        0
    );
    t.tv_sec as u64 * 1_000_000_000 + t.tv_nsec as u64
}
fn read(p: &Path, key: &str) -> Result<String, String> {
    fs::read_to_string(p.join(key))
        .map(|s| s.trim().to_owned())
        .map_err(|e| e.to_string())
}
pub fn identity(container: &str) -> Result<std::path::PathBuf, String> {
    let (serial, port) = container.split_once('@').ok_or("Invalid USB selection")?;
    if !matches!(serial.len(), 8 | 14)
        || !serial.bytes().all(|b| b.is_ascii_hexdigit())
        || port.len() > 40
        || port.split_once('-').is_none_or(|(bus, socket)| {
            bus.parse::<u16>().unwrap_or(0) == 0 || socket.parse::<u8>().unwrap_or(0) == 0
        })
        || !port
            .bytes()
            .all(|b| b.is_ascii_digit() || b == b'-' || b == b'.')
    {
        return Err("Invalid USB selection".into());
    }
    let p = fs::canonicalize(Path::new("/sys/bus/usb/devices").join(port))
        .map_err(|_| "Selected USB attachment is absent")?;
    if read(&p, "serial")? != serial
        || read(&p, "idVendor")? != "0b95"
        || read(&p, "idProduct")? != "1790"
        || !matches!(
            (
                read(&p, "bcdDevice")?.as_str(),
                read(&p, "bConfigurationValue")?.as_str()
            ),
            ("0500", "1") | ("0581", "2")
        )
        || read(&p, "speed")?.parse::<u32>().unwrap_or(0) < 5000
    {
        return Err("Host USB timing requires the selected SuperSpeed TimeStick V3.".into());
    }
    Ok(p)
}

// Sample a transition, rather than treating an arbitrary read within a 125 us
// microframe as its beginning. Reject missed frames and scheduling stalls.
pub fn edge(mut sample: impl FnMut() -> (u64, u32, u64)) -> Result<(u32, u64, u64, u64), String> {
    let (mut before, mut frame, after) = sample();
    let deadline = after.saturating_add(2_000_000);
    loop {
        let (next_before, next, next_after) = sample();
        if next_after < next_before || next_before < before || next_after > deadline {
            return Err("USB microframe observation was delayed.".into());
        }
        if next != frame {
            if next != (frame + 1) & 0x3fff || next_after - before > 125_000 {
                return Err("USB microframe transition was missed.".into());
            }
            return Ok((
                next,
                before + (next_after - before) / 2,
                next_after,
                125_000 + (next_after - before) / 2,
            ));
        }
        before = next_before;
        frame = next;
        std::hint::spin_loop();
    }
}

struct Mapping(*mut libc::c_void, usize);
impl Drop for Mapping {
    fn drop(&mut self) {
        unsafe {
            libc::munmap(self.0, self.1);
        }
    }
}
impl Mapping {
    fn word(&self, offset: usize) -> Result<u32, String> {
        if offset % 4 != 0 || offset.checked_add(4).is_none_or(|n| n > self.1) {
            return Err("USB controller register is outside BAR0.".into());
        }
        Ok(u32::from_le(unsafe {
            std::ptr::read_volatile(self.0.cast::<u8>().add(offset).cast::<u32>())
        }))
    }
}
fn kernel_edge(
    line: &str,
    container: &str,
    attachment: &str,
    controller: &str,
    boot: u32,
    start: u64,
    end: u64,
) -> Result<Value, String> {
    let bad = "Invalid or stale Time Stick PTM driver observation.";
    let fields: Vec<_> = line.split_ascii_whitespace().collect();
    let serial = container.split_once('@').ok_or(bad)?.0;
    if fields.len() != 9
        || fields[0] != "1"
        || fields[1] != serial
        || fields[2] != attachment
        || fields[3] != controller
        || !matches!(fields[8], "native" | "intel-gen1")
    {
        return Err(bad.into());
    }
    let epoch = fields[4].parse::<u32>().map_err(|_| bad)?;
    let frame = fields[5].parse::<u32>().map_err(|_| bad)?;
    let lo = fields[6].parse::<u64>().map_err(|_| bad)?;
    let hi = fields[7].parse::<u64>().map_err(|_| bad)?;
    if frame >= 16384
        || lo < start
        || lo >= hi
        || hi > end
        || hi - lo > 10000
        || end - start > 50_000_000
    {
        return Err(bad.into());
    }
    let generation =
        crc32fast::hash(format!("{boot}:{container}:{attachment}:{controller}:{epoch}").as_bytes());
    Ok(
        json!({"container":container, "attachment":attachment, "frame":frame,
              "reference":(lo+(hi-lo)/2).to_string(), "observed":hi.to_string(),
              "uncertainty":125_000+(hi-lo)/2, "generation":generation, "controller":controller,
              "driver":"timestick-ptm-v1", "responder":fields[8], "accuracyQualified":false}),
    )
}

fn driver_read(usb: &Path) -> Result<Option<String>, String> {
    for _ in 0..4 {
        match fs::read_to_string(usb.join("ispcs_ptm")) {
            Ok(line) => return Ok(Some(line)),
            Err(e) if e.kind() == std::io::ErrorKind::WouldBlock => continue,
            Err(e) if e.kind() == std::io::ErrorKind::NotFound => return Ok(None),
            Err(e) => return Err(format!("Time Stick PTM driver read failed: {e}")),
        }
    }
    Err("USB microframe transition was delayed.".into())
}

pub fn observe(container: &str, boot_generation: u32) -> Result<Value, String> {
    let usb = identity(container)?;
    let attachment = read(&usb, "devnum")?;
    let pci = usb
        .ancestors()
        .find(|p| p.join("vendor").exists() && p.join("class").exists())
        .ok_or("USB host PCI controller was not found")?;
    let start = monotonic();
    if let Some(line) = driver_read(&usb)? {
        let end = monotonic();
        if identity(container)? != usb || read(&usb, "devnum")? != attachment {
            return Err("Time Stick changed during PTM observation.".into());
        }
        return kernel_edge(
            &line,
            container,
            &attachment,
            pci.file_name()
                .and_then(|n| n.to_str())
                .ok_or("Invalid controller")?,
            boot_generation,
            start,
            end,
        );
    }
    if read(&usb, "bcdDevice")? != "0500" || Path::new("/sys/module/timestick_ptm_host").exists() {
        return Err("No calibrated driver for this attachment. Use a direct SuperSpeed port and check time-card-studio.ptm-status.".into());
    }
    // Preserve legacy MIDI support on previously configured 7f6e hosts.
    if read(pci, "vendor")? != "0x8086"
        || read(pci, "device")? != "0x7f6e"
        || read(pci, "class")? != "0x0c0330"
        || read(pci, "power/runtime_status")? != "active"
    {
        return Err("This USB controller has no qualified Linux host timing adapter.".into());
    }
    let resources = read(pci, "resource")?;
    let first: Vec<_> = resources
        .lines()
        .next()
        .ok_or("Missing BAR0")?
        .split_whitespace()
        .collect();
    let number =
        |s: &str| u64::from_str_radix(s.trim_start_matches("0x"), 16).map_err(|_| "Invalid BAR0");
    if first.len() != 3 {
        return Err("Invalid BAR0".into());
    }
    let (start, end, flags) = (number(first[0])?, number(first[1])?, number(first[2])?);
    let size = end
        .checked_sub(start)
        .and_then(|n| n.checked_add(1))
        .ok_or("Invalid BAR0 size")?;
    if start == 0 || !(0x9000..=0x100000).contains(&size) || flags & 0x200 == 0 {
        return Err("Unexpected USB BAR0".into());
    }
    let file = fs::File::open(pci.join("resource0")).map_err(|_| {
        "Host USB timing needs the Time Card Studio clock service and hardware-observe permission."
    })?;
    let ptr = unsafe {
        libc::mmap(
            std::ptr::null_mut(),
            size as usize,
            libc::PROT_READ,
            libc::MAP_SHARED,
            file.as_raw_fd(),
            0,
        )
    };
    if ptr == libc::MAP_FAILED {
        return Err("Linux refused read-only USB controller mapping.".into());
    }
    let mapping = Mapping(ptr, size as usize);
    let cap = mapping.word(0)?;
    let runtime = (mapping.word(0x18)? & !0x1f) as usize;
    if (cap & 0xff) < 0x20
        || !(0x100..=0x120).contains(&(cap >> 16))
        || runtime < 0x20
        || runtime + 4 > size as usize
    {
        return Err("Invalid xHCI runtime register layout.".into());
    }
    // This is diagnostic readback only. The service never enables vendor PTM.
    let gen1_setting = mapping.word(0x8e64)?;
    let (frame, reference, observed, uncertainty) = edge(|| {
        let before = monotonic();
        let frame = mapping.word(runtime).unwrap() & 0x3fff;
        (before, frame, monotonic())
    })?;
    if identity(container)? != usb
        || read(&usb, "devnum")? != attachment
        || read(pci, "power/runtime_status")? != "active"
    {
        return Err("USB attachment changed during clock observation.".into());
    }
    let generation =
        crc32fast::hash(format!("{boot_generation}:{container}:{attachment}").as_bytes());
    Ok(
        json!({"container":container,"attachment":attachment,"frame":frame,
        "reference":reference.to_string(),"observed":observed.to_string(),"uncertainty":uncertainty,
        "generation":generation,"controller":pci.file_name().unwrap().to_string_lossy(),
        "gen1Setting":format!("{gen1_setting:08x}"),"accuracyQualified":false}),
    )
}

pub fn timeout() -> Duration {
    Duration::from_millis(100)
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn kernel_reports_are_fresh_and_bound_to_the_selected_attachment() {
        let parse = |s: &str| kernel_edge(s, "00001234@4-9", "13", "0000:31:14.0", 4, 8000, 10000);
        let line = "1 00001234 13 0000:31:14.0 20 16383 8300 8500 native";
        let valid = parse(line).unwrap();
        assert_eq!(valid["reference"], "8400");
        assert_ne!(
            valid["generation"],
            parse(&line.replace(" 20 ", " 21 ")).unwrap()["generation"]
        );
        for (a, b) in [
            ("1234", "1235"),
            (" 13 ", " 14 "),
            ("31:14", "30:14"),
            ("16383", "16384"),
            ("8300", "7500"),
            ("8500", "12500"),
            ("native", "unavailable"),
        ] {
            assert!(parse(&line.replace(a, b)).is_err());
        }
    }
    #[test]
    fn transition_wraps_and_brackets_boundary() {
        let mut samples = [(100, 16383, 110), (120, 16383, 130), (140, 0, 150)].into_iter();
        assert_eq!(
            edge(|| samples.next().unwrap()).unwrap(),
            (0, 135, 150, 125015)
        );
    }
    #[test]
    fn skipped_frames_and_preemption_are_rejected() {
        for second in [(140, 3, 150), (140, 2, 200_150), (90, 2, 100)] {
            let mut samples = [(100, 1, 110), second].into_iter();
            assert!(edge(|| samples.next().unwrap()).is_err());
        }
    }
    #[test]
    fn selection_cannot_escape_sysfs() {
        for value in [
            "../etc/passwd",
            "000032DB@../../proc",
            "000032DB@4-7/..",
            "@4-7",
        ] {
            assert!(identity(value).is_err());
        }
    }
}
