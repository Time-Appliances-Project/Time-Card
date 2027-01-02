use serde_json::{json, Value};
use std::{
    ffi::CStr,
    fs::{File, OpenOptions},
    io::{self, Read},
    mem::{size_of, zeroed},
    os::fd::{AsRawFd, RawFd},
    os::unix::fs::OpenOptionsExt,
};

#[repr(C)]
#[derive(Clone, Copy, Default)]
struct ClockTime {
    sec: i64,
    nsec: u32,
    reserved: u32,
}

#[repr(C)]
#[derive(Clone, Default)]
pub struct Caps {
    pub max_adj: i32,
    alarm: i32,
    pub inputs: i32,
    pub outputs: i32,
    pps: i32,
    pub pins: i32,
    cross_timestamp: i32,
    adjust_phase: i32,
    max_phase_adj: i32,
    reserved: [i32; 11],
}

#[repr(C)]
#[derive(Clone, Copy)]
struct Pin {
    name: [libc::c_char; 64],
    index: u32,
    function: u32,
    channel: u32,
    reserved: [u32; 5],
}

#[repr(C)]
struct External {
    index: u32,
    flags: u32,
    reserved: [u32; 2],
}

#[repr(C)]
struct Periodic {
    start: ClockTime,
    period: ClockTime,
    index: u32,
    flags: u32,
    on: ClockTime,
}

#[repr(C)]
struct Event {
    timestamp: ClockTime,
    index: u32,
    flags: u32,
    reserved: [u32; 2],
}

fn checked(rc: i32) -> io::Result<()> {
    if rc == -1 {
        Err(io::Error::last_os_error())
    } else {
        Ok(())
    }
}

// Linux UAPI on the x86_64 and aarch64 desktop targets. The same definitions
// are in linux/ptp_clock.h. Use the strict v2 request for a selected edge.
fn ioctl<T>(
    fd: RawFd,
    direction: libc::c_ulong,
    nr: libc::c_ulong,
    value: &mut T,
) -> io::Result<()> {
    let request = (direction << 30)
        | ((size_of::<T>() as libc::c_ulong) << 16)
        | (b'=' as libc::c_ulong) << 8
        | nr;
    checked(unsafe { libc::ioctl(fd, request as _, value) })
}

pub struct Phc {
    file: File,
    pub caps: Caps,
    original_freq: Option<libc::c_long>,
    pps: Option<(Pin, u32, u32)>,
}

impl Phc {
    pub fn open(index: u32, write: bool) -> io::Result<Self> {
        let file = OpenOptions::new()
            .read(true)
            .write(write)
            .custom_flags(libc::O_NONBLOCK | libc::O_NOFOLLOW | libc::O_CLOEXEC)
            .open(format!("/dev/ptp{index}"))?;
        let mut caps = Caps::default();
        ioctl(file.as_raw_fd(), 2, 1, &mut caps)?;
        Ok(Self {
            file,
            caps,
            original_freq: None,
            pps: None,
        })
    }

    fn clock(&self) -> libc::clockid_t {
        (!self.file.as_raw_fd() << 3) | 3
    }

    pub fn pin_info(&self) -> io::Result<Vec<Value>> {
        (0..self.caps.pins.max(0) as u32)
            .map(|index| {
                let pin = self.pin(index)?;
                let name = unsafe { CStr::from_ptr(pin.name.as_ptr()) }.to_string_lossy();
                Ok(json!({"index":index,"name":name,"function":pin.function,"channel":pin.channel}))
            })
            .collect()
    }

    fn pin(&self, index: u32) -> io::Result<Pin> {
        let mut pin: Pin = unsafe { zeroed() };
        pin.index = index;
        ioctl(self.file.as_raw_fd(), 3, 6, &mut pin)?;
        Ok(pin)
    }

    pub fn initialize(&mut self, tai_offset: Option<i64>) -> io::Result<()> {
        let mut query: libc::timex = unsafe { zeroed() };
        checked(unsafe { libc::clock_adjtime(self.clock(), &mut query) })?;
        self.original_freq = Some(query.freq);
        self.set_frequency(0)?;
        if let Some(offset) = tai_offset {
            let mut now: libc::timespec = unsafe { zeroed() };
            checked(unsafe { libc::clock_gettime(libc::CLOCK_REALTIME, &mut now) })?;
            now.tv_sec += offset;
            checked(unsafe { libc::clock_settime(self.clock(), &now) })?;
        }
        Ok(())
    }

    fn set_scaled_frequency(&self, scaled: libc::c_long) -> io::Result<libc::c_long> {
        let mut adjustment: libc::timex = unsafe { zeroed() };
        adjustment.modes = libc::ADJ_FREQUENCY;
        adjustment.freq = scaled;
        checked(unsafe { libc::clock_adjtime(self.clock(), &mut adjustment) })?;
        let mut observed: libc::timex = unsafe { zeroed() };
        checked(unsafe { libc::clock_adjtime(self.clock(), &mut observed) })?;
        Ok(observed.freq)
    }

    pub fn set_frequency(&self, ppb: i64) -> io::Result<f64> {
        if ppb.unsigned_abs() > self.caps.max_adj.max(0) as u64 {
            return Err(io::Error::new(
                io::ErrorKind::InvalidInput,
                "Correction exceeds the PHC frequency limit.",
            ));
        }
        let observed = self.set_scaled_frequency((ppb as f64 * 65.536).round() as _)?;
        Ok(observed as f64 / 65.536)
    }

    pub fn step(&self, ns: i64) -> io::Result<()> {
        let mut adjustment: libc::timex = unsafe { zeroed() };
        adjustment.modes = libc::ADJ_SETOFFSET | libc::ADJ_NANO;
        adjustment.time.tv_sec = ns.div_euclid(1_000_000_000);
        adjustment.time.tv_usec = ns.rem_euclid(1_000_000_000);
        checked(unsafe { libc::clock_adjtime(self.clock(), &mut adjustment) })
    }

    fn external(&self, channel: u32, flags: u32) -> io::Result<()> {
        ioctl(
            self.file.as_raw_fd(),
            1,
            11,
            &mut External {
                index: channel,
                flags,
                reserved: [0; 2],
            },
        )
    }

    fn periodic(&self, channel: u32, enabled: bool, width: Option<u32>) -> io::Result<()> {
        let mut now: libc::timespec = unsafe { zeroed() };
        if enabled {
            checked(unsafe { libc::clock_gettime(self.clock(), &mut now) })?;
        }
        let mut request = Periodic {
            start: ClockTime {
                sec: if enabled { now.tv_sec + 2 } else { 0 },
                ..ClockTime::default()
            },
            period: ClockTime {
                sec: i64::from(enabled),
                ..ClockTime::default()
            },
            index: channel,
            flags: if width.is_some() { 2 } else { 0 },
            on: ClockTime {
                nsec: width.unwrap_or(0),
                ..ClockTime::default()
            },
        };
        ioctl(
            self.file.as_raw_fd(),
            1,
            if width.is_some() { 12 } else { 3 },
            &mut request,
        )
    }

    pub fn disable_pps(&mut self) -> io::Result<()> {
        if let Some((mut original, function, channel)) = self.pps {
            if function == 1 {
                self.external(channel, 0)?;
            } else {
                self.periodic(channel, false, None)?;
            }
            ioctl(self.file.as_raw_fd(), 1, 7, &mut original)?;
            self.pps = None;
        }
        Ok(())
    }

    pub fn configure_pps(
        &mut self,
        index: u32,
        channel: u32,
        function: u32,
        edges: u32,
        width: Option<u32>,
    ) -> io::Result<()> {
        let limit = if function == 1 {
            self.caps.inputs
        } else {
            self.caps.outputs
        };
        if index >= self.caps.pins.max(0) as u32 || channel >= limit.max(0) as u32 {
            return Err(io::Error::new(
                io::ErrorKind::InvalidInput,
                "PPS pin or channel is outside the driver capabilities.",
            ));
        }
        self.disable_pps()?;
        let original = self.pin(index)?;
        if original.function != 0 {
            return Err(io::Error::new(
                io::ErrorKind::AlreadyExists,
                "This PPS pin is already configured.",
            ));
        }
        let mut selected = Pin {
            function,
            channel,
            ..original
        };
        ioctl(self.file.as_raw_fd(), 1, 7, &mut selected)?;
        self.pps = Some((original, function, channel));
        let result = if function == 1 {
            self.external(channel, 1 | edges)
        } else {
            self.periodic(channel, true, width)
        };
        if result.is_err() {
            let _ = self.disable_pps();
        }
        result
    }

    pub fn events(&mut self) -> io::Result<Vec<Value>> {
        let Some((_, 1, channel)) = self.pps else {
            return Ok(vec![]);
        };
        let mut output = vec![];
        for _ in 0..32 {
            let mut raw = [0u8; size_of::<Event>()];
            match self.file.read(&mut raw) {
                Ok(n) if n == raw.len() => {
                    let e = unsafe { raw.as_ptr().cast::<Event>().read_unaligned() };
                    if e.index == channel && e.timestamp.nsec < 1_000_000_000 {
                        output.push(json!({"channel":channel,"seconds":e.timestamp.sec.to_string(),"nanoseconds":e.timestamp.nsec}));
                    }
                }
                Ok(0) => break,
                Ok(_) => {
                    return Err(io::Error::new(
                        io::ErrorKind::InvalidData,
                        "Incomplete PPS event.",
                    ))
                }
                Err(e) if e.kind() == io::ErrorKind::WouldBlock => break,
                Err(e) => return Err(e),
            }
        }
        Ok(output)
    }

    pub fn pps_active(&self) -> bool {
        self.pps.is_some()
    }
}

impl Drop for Phc {
    fn drop(&mut self) {
        if let Err(error) = self.disable_pps() {
            eprintln!("TimeNIC PPS cleanup: {error}");
        }
        if let Some(frequency) = self.original_freq.take() {
            if let Err(error) = self.set_scaled_frequency(frequency) {
                eprintln!("TimeNIC PHC cleanup: {error}");
            }
        }
    }
}
