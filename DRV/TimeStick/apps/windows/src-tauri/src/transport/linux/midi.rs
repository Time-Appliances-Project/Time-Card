use super::Inbox;
use std::{
    fs::{self, File, OpenOptions},
    io::{Read, Write},
    os::unix::{fs::OpenOptionsExt, io::AsRawFd},
    path::{Path, PathBuf},
    sync::{
        atomic::{AtomicBool, Ordering},
        Arc, Mutex,
    },
    thread::{self, JoinHandle},
    time::{Duration, Instant},
};

extern "C" {
    fn ispcs_midi_prepare(fd: libc::c_int) -> libc::c_int;
    fn ispcs_midi_output_empty(fd: libc::c_int) -> libc::c_int;
    fn ispcs_midi_drop(fd: libc::c_int);
}

pub struct Device {
    pub container: String,
    pub name: String,
    pub input: String,
    pub output: String,
    path: PathBuf,
}

fn attribute(path: &Path, name: &str) -> Option<String> {
    fs::read_to_string(path.join(name))
        .ok()
        .map(|s| s.trim().to_owned())
}

fn usb_identity(node: &Path) -> Option<(String, String)> {
    let canonical = fs::canonicalize(node).ok()?;
    for ancestor in canonical.ancestors() {
        if attribute(ancestor, "idVendor").as_deref() != Some("0b95") {
            continue;
        }
        if attribute(ancestor, "idProduct").as_deref() != Some("1790") {
            return None;
        }
        let serial = attribute(ancestor, "serial")?;
        if serial.is_empty()
            || serial.len() > 64
            || !serial.bytes().all(|b| b.is_ascii_alphanumeric())
        {
            return None;
        }
        let port = ancestor.file_name()?.to_str()?;
        return Some((format!("{serial}@{port}"), serial));
    }
    None
}

pub fn devices() -> Result<Vec<Device>, String> {
    let entries = match fs::read_dir("/sys/class/sound") {
        Ok(v) => v,
        Err(e) if e.kind() == std::io::ErrorKind::NotFound => return Ok(vec![]),
        Err(e) => return Err(format!("Cannot inspect MIDI devices: {e}")),
    };
    let mut result = vec![];
    for entry in entries.flatten() {
        let name = entry.file_name().to_string_lossy().into_owned();
        if !name.starts_with("midiC") {
            continue;
        }
        let Some((container, serial)) = usb_identity(&entry.path()) else {
            continue;
        };
        let path = PathBuf::from("/dev/snd").join(&name);
        let identity = format!("{container}/{name}");
        result.push(Device {
            container,
            name: format!("Time Stick {serial} ({name})"),
            input: identity.clone(),
            output: identity,
            path,
        });
    }
    // Never pair different sticks by a shared friendly name.
    let containers: Vec<_> = result.iter().map(|d| d.container.clone()).collect();
    result.retain(|d| containers.iter().filter(|v| **v == d.container).count() == 1);
    result.sort_by(|a, b| a.input.cmp(&b.input));
    Ok(result)
}

pub struct Connection {
    pub container: String,
    output: File,
    stop: Arc<AtomicBool>,
    reader: Option<JoinHandle<()>>,
    inbox: Arc<Mutex<Inbox>>,
}

impl Connection {
    pub fn open(d: &Device, inbox: Arc<Mutex<Inbox>>) -> Result<Self, String> {
        let fresh = devices()?;
        if !fresh.iter().any(|v| v.input == d.input && v.path == d.path) {
            return Err("The selected Time Stick was disconnected or moved.".into());
        }
        let output = OpenOptions::new().read(true).write(true)
            .custom_flags(libc::O_NONBLOCK | libc::O_CLOEXEC)
            .open(&d.path).map_err(|e| {
                if e.kind() == std::io::ErrorKind::PermissionDenied {
                    "Time Stick MIDI access is denied. Connect Time Card Studio's ALSA permission in the Snap Store permissions panel (sudo snap connect time-card-studio:alsa).".to_owned()
                } else { format!("Cannot open Time Stick MIDI: {e}") }
            })?;
        if unsafe { ispcs_midi_prepare(output.as_raw_fd()) } != 0 {
            return Err("Could not configure the Time Stick MIDI output queue.".into());
        }
        let mut input = output.try_clone().map_err(|e| e.to_string())?;
        let stop = Arc::new(AtomicBool::new(false));
        let done = stop.clone();
        let queue = inbox.clone();
        let reader = thread::spawn(move || {
            let mut bytes = [0u8; 4096];
            let fault = loop {
                if done.load(Ordering::Acquire) {
                    return;
                }
                let mut fd = libc::pollfd {
                    fd: input.as_raw_fd(),
                    events: libc::POLLIN,
                    revents: 0,
                };
                let count = unsafe { libc::poll(&mut fd, 1, 50) };
                if count < 0 {
                    if std::io::Error::last_os_error().kind() == std::io::ErrorKind::Interrupted {
                        continue;
                    }
                    break "Time Stick MIDI polling failed.";
                }
                if fd.revents & (libc::POLLERR | libc::POLLHUP | libc::POLLNVAL) != 0 {
                    break "Time Stick disconnected.";
                }
                if count == 0 {
                    continue;
                }
                match input.read(&mut bytes) {
                    Ok(0) => break "Time Stick MIDI input closed.",
                    Ok(n) => {
                        let received = super::clock::now();
                        let Ok(mut q) = queue.lock() else {
                            return;
                        };
                        if q.bytes + n > 65536 || q.chunks.len() >= 256 {
                            q.overflow = true;
                            break "Time Stick MIDI input overflowed. Restart the timing session.";
                        }
                        if let Some(capture) = q.capture.as_mut() {
                            capture.feed(&bytes[..n], received);
                        }
                        q.firmware.feed(&bytes[..n]);
                        q.included.feed(&bytes[..n]);
                        q.bytes += n;
                        q.chunks.push_back(bytes[..n].to_vec());
                    }
                    Err(e)
                        if matches!(
                            e.kind(),
                            std::io::ErrorKind::WouldBlock | std::io::ErrorKind::Interrupted
                        ) =>
                    {
                        ()
                    }
                    Err(_) => break "Time Stick MIDI read failed.",
                }
            };
            if let Ok(mut q) = queue.lock() {
                q.fault = Some(fault.into());
            }
        });
        Ok(Self {
            container: d.container.clone(),
            output,
            stop,
            reader: Some(reader),
            inbox,
        })
    }

    pub fn send(&self, bytes: &[u8]) -> Result<(), String> {
        {
            let mut queue = self.inbox.lock().map_err(|_| "USB queue unavailable")?;
            if queue.fault.is_some() {
                return Err("Time Stick disconnected.".into());
            }
            queue.included.sent(bytes);
        }
        let deadline = Instant::now() + Duration::from_millis(400);
        let mut remaining = bytes;
        let mut output = &self.output;
        while !remaining.is_empty() {
            match output.write(remaining) {
                Ok(0) => return Err("Time Stick MIDI output closed.".into()),
                Ok(n) => remaining = &remaining[n..],
                Err(e) if e.kind() == std::io::ErrorKind::Interrupted => continue,
                Err(e) if e.kind() == std::io::ErrorKind::WouldBlock => {
                    if Instant::now() >= deadline {
                        return Err(
                            "Time Stick MIDI output timed out; no command was retried.".into()
                        );
                    }
                    let mut fd = libc::pollfd {
                        fd: self.output.as_raw_fd(),
                        events: libc::POLLOUT,
                        revents: 0,
                    };
                    unsafe {
                        libc::poll(&mut fd, 1, 10);
                    }
                    if fd.revents & (libc::POLLERR | libc::POLLHUP | libc::POLLNVAL) != 0 {
                        return Err("Time Stick disconnected during output.".into());
                    }
                }
                Err(e) => return Err(format!("Time Stick MIDI write failed: {e}")),
            }
        }
        Ok(())
    }

    pub fn close(mut self) {
        self.finish();
    }
    fn finish(&mut self) {
        if self.reader.is_none() { return; }
        // Allow best-effort shutdown frames to leave the bounded output queue.
        // A failed endpoint must not make close() wait for ALSA's ten-second
        // implicit drain, or carry an old command into a newly booted updater.
        let deadline = Instant::now() + Duration::from_millis(100);
        while unsafe { ispcs_midi_output_empty(self.output.as_raw_fd()) } == 0 && Instant::now() < deadline {
            thread::sleep(Duration::from_millis(2));
        }
        unsafe { ispcs_midi_drop(self.output.as_raw_fd()); }
        self.stop.store(true, Ordering::Release);
        if let Some(reader) = self.reader.take() {
            let _ = reader.join();
        }
    }
}
impl Drop for Connection {
    fn drop(&mut self) {
        self.finish();
    }
}
