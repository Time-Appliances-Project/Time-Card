mod phc;

use phc::Phc;
use serde_json::{json, Value};
use std::{
    fs::{self, OpenOptions},
    io::{BufRead, BufReader, Read, Write},
    os::{
        fd::AsRawFd,
        unix::{
            fs::{FileTypeExt, MetadataExt, OpenOptionsExt, PermissionsExt},
            net::{UnixListener, UnixStream},
            process::CommandExt,
        },
    },
    path::{Path, PathBuf},
    process::{Child, Command, Stdio},
    sync::{
        atomic::{AtomicBool, Ordering},
        mpsc::{self, Receiver},
    },
    time::{Duration, Instant},
};

const POLL: Duration = Duration::from_millis(30);
const LEASE: Duration = Duration::from_secs(6);
static SHUTDOWN: AtomicBool = AtomicBool::new(false);
extern "C" fn shutdown(_: libc::c_int) {
    SHUTDOWN.store(true, Ordering::Relaxed);
}

fn system_error(error: std::io::Error) -> String {
    error.to_string()
}

fn read(path: impl AsRef<Path>) -> Option<String> {
    fs::read_to_string(path).ok().map(|s| s.trim().to_owned())
}

fn phc_index(path: &Path) -> Option<u32> {
    [path.join("device/ptp"), path.join("ptp")]
        .iter()
        .filter_map(|dir| fs::read_dir(dir).ok())
        .flatten()
        .flatten()
        .find_map(|entry| {
            entry
                .file_name()
                .to_str()?
                .strip_prefix("ptp")?
                .parse()
                .ok()
        })
}

fn adapter_name(args: &Value) -> Result<&str, String> {
    args["adapter"]
        .as_str()
        .filter(|name| {
            !name.is_empty()
                && name.len() < 16
                && name
                    .bytes()
                    .all(|b| b.is_ascii_alphanumeric() || matches!(b, b'-' | b'_' | b'.'))
                && !matches!(*name, "." | "..")
        })
        .ok_or_else(|| "Choose a valid Ethernet adapter.".into())
}

fn adapters() -> Result<Value, String> {
    let mut rows = Vec::new();
    for entry in fs::read_dir("/sys/class/net")
        .map_err(system_error)?
        .flatten()
    {
        let path = entry.path();
        let Some(index) = phc_index(&path) else {
            continue;
        };
        if read(path.join("type")).as_deref() != Some("1") || path.join("wireless").exists() {
            continue;
        }
        let capability = Phc::open(index, false).ok();
        let name = entry.file_name();
        rows.push(json!({
            "id":name.to_string_lossy(),"label":name.to_string_lossy(),"up":read(path.join("carrier")).as_deref()==Some("1"),
            "clock":format!("/dev/ptp{index}"),"timestampSource":"Hardware PHC",
            "canRun":capability.is_some(),"maxPpb":capability.as_ref().map(|p|p.caps.max_adj),
            "ppsInputs":capability.as_ref().map(|p|p.caps.inputs).unwrap_or(0),
            "ppsOutputs":capability.as_ref().map(|p|p.caps.outputs).unwrap_or(0),
            "pins":capability.and_then(|p|p.pin_info().ok()).unwrap_or_default(),
        }));
    }
    rows.sort_by(|a, b| a["id"].as_str().cmp(&b["id"].as_str()));
    Ok(json!(rows))
}

#[derive(Clone, Copy, PartialEq)]
enum Role {
    Waiting,
    Follower,
    Grandmaster,
}
impl Role {
    fn label(self) -> &'static str {
        match self {
            Self::Waiting => "waiting",
            Self::Follower => "follower",
            Self::Grandmaster => "grandmaster",
        }
    }
}

fn role_from_log(line: &str) -> Option<Role> {
    let (_, port) = line.split_once("]: port 1 (")?;
    let (_, next) = port.split_once(" to ")?;
    match next.split_whitespace().next()? {
        "MASTER" => Some(Role::Grandmaster),
        "SLAVE" | "UNCALIBRATED" => Some(Role::Follower),
        "LISTENING" | "FAULTY" | "DISABLED" | "PASSIVE" | "PRE_MASTER" => Some(Role::Waiting),
        _ => None,
    }
}

fn measurement(line: &str) -> Option<(f64, i64, i64)> {
    let (time, data) = line.strip_prefix("ptp4l[")?.split_once("]: ")?;
    let (offset, rest) = data
        .strip_prefix("master offset ")?
        .trim_start()
        .split_once(' ')?;
    let (_, delay) = rest.split_once("path delay ")?;
    Some((
        time.parse().ok()?,
        offset.parse().ok()?,
        delay.trim().parse().ok()?,
    ))
}

struct Run {
    id: String,
    adapter: String,
    clock: Phc,
    child: Child,
    log: Receiver<String>,
    config: PathBuf,
    control: PathBuf,
    observe: PathBuf,
    role: Role,
    generation: u64,
    cursor: u64,
    latest: Option<Value>,
    last_sample: Instant,
    expires: Instant,
    stepped: bool,
    step_limit: i64,
    last_applied: u64,
    suppress_until: Instant,
    fault: Option<String>,
    domain: u64,
    pmc: PathBuf,
    next_stats: Instant,
    stats_reader: Option<Receiver<Value>>,
    stats: Value,
}

impl Run {
    fn start(args: &Value, root: &Path, executable: &Path) -> Result<Self, String> {
        let name = adapter_name(args)?;
        let path = PathBuf::from("/sys/class/net").join(name);
        let index = phc_index(&path).ok_or("The selected interface has no PTP hardware clock.")?;
        if read(path.join("carrier")).as_deref() != Some("1") {
            return Err(format!(
                "{name} has no Ethernet link. Connect it to a PTP peer."
            ));
        }
        let domain = args["domain"]
            .as_u64()
            .filter(|n| *n <= 255)
            .ok_or("PTP domain must be 0 to 255.")?;
        let (client_only, server_only) = match args["role"].as_str() {
            Some("follower") => (1, 0),
            Some("grandmaster") => (0, 1),
            Some("automatic") => (0, 0),
            _ => return Err("Choose a PTP role.".into()),
        };
        let transport = match args["transport"].as_str() {
            Some("l2") => "L2",
            Some("udp4") => "UDPv4",
            _ => return Err("Choose IPv4 or Layer 2.".into()),
        };
        let tai = args["taiOffset"]
            .as_i64()
            .filter(|n| (0..=100).contains(n))
            .ok_or("Invalid TAI−UTC offset.")?;
        let limit = args["stepThresholdNs"]
            .as_i64()
            .filter(|n| (0..=1_000_000).contains(n))
            .ok_or("Invalid startup step threshold.")?;
        if !executable.is_file() {
            return Err("LinuxPTP is unavailable. Install ptp4l or reinstall the Snap.".into());
        }
        let mut clock = Phc::open(index, true).map_err(system_error)?;
        let id = uuid::Uuid::new_v4().simple().to_string();
        // Ubuntu's stock ptp4l AppArmor policy permits the runtime paths
        // used by timemaster. The confined Snap uses its own directory.
        let directory = if std::env::var_os("SNAP").is_some() {
            root.to_path_buf()
        } else {
            PathBuf::from("/run/timemaster")
        };
        fs::create_dir_all(&directory).map_err(system_error)?;
        let config = directory.join(format!("ptp4l.{id}.conf"));
        let control = directory.join(format!("ptp4l.{id}.socket"));
        let observe = directory.join(format!("ptp4lro.{id}.socket"));
        let settings = format!(
            "[global]\ndomainNumber {domain}\nclientOnly {client_only}\nserverOnly {server_only}\nnetwork_transport {transport}\ndelay_mechanism E2E\ndelay_filter_length 3\ntime_stamping hardware\nfree_running 1\nfreq_est_interval -10\nsummary_interval -10\nsanity_freq_limit 0\nclockClass 248\ntimeSource 0xA0\nutc_offset {tai}\nuds_address {}\nuds_ro_address {}\nuds_file_mode 0600\nuds_ro_file_mode 0600\n",
            control.display(), observe.display(),
        );
        let now = Instant::now();
        let start = (|| {
            OpenOptions::new()
                .write(true)
                .create_new(true)
                .mode(0o600)
                .open(&config)
                .and_then(|mut output| output.write_all(settings.as_bytes()))
                .map_err(system_error)?;
            clock
                .initialize((client_only == 0).then_some(tai))
                .map_err(system_error)?;
            let mut command = Command::new(executable);
            command
                .arg("-i")
                .arg(name)
                .arg("-f")
                .arg(&config)
                .args(["-m", "-q"])
                .stdout(Stdio::piped())
                .stderr(Stdio::inherit())
                .env("LC_ALL", "C");
            // A crashed service must not leave ptp4l announcing on the network.
            let parent = std::process::id();
            unsafe {
                command.pre_exec(move || {
                    if libc::prctl(libc::PR_SET_PDEATHSIG, libc::SIGTERM) != 0 {
                        return Err(std::io::Error::last_os_error());
                    }
                    if libc::getppid() as u32 != parent {
                        return Err(std::io::Error::other("TimeNIC service stopped."));
                    }
                    Ok(())
                });
            }
            command.spawn().map_err(system_error)
        })();
        let mut child = match start {
            Ok(child) => child,
            Err(e) => {
                let _ = fs::remove_file(&config);
                return Err(e);
            }
        };
        let output = child.stdout.take().expect("ptp4l stdout is piped");
        let (send, log) = mpsc::sync_channel(256);
        std::thread::spawn(move || {
            for line in BufReader::new(output).lines().map_while(Result::ok) {
                if send.send(line).is_err() {
                    break;
                }
            }
        });
        Ok(Self {
            id,
            adapter: name.into(),
            clock,
            child,
            log,
            config,
            control,
            observe,
            role: Role::Waiting,
            generation: 0,
            cursor: 0,
            latest: None,
            last_sample: now,
            expires: now + LEASE,
            stepped: false,
            step_limit: limit,
            last_applied: 0,
            suppress_until: now,
            fault: None,
            domain,
            pmc: executable.with_file_name("pmc"),
            next_stats: now,
            stats_reader: None,
            stats: Value::Null,
        })
    }

    fn tick(&mut self) {
        while let Ok(line) = self.log.try_recv() {
            if let Some(role) = role_from_log(&line) {
                if self.role != role {
                    if let Err(error) = self.clock.set_frequency(0) {
                        self.fault = Some(error.to_string());
                    }
                    self.role = role;
                    self.generation += 1;
                    self.latest = None;
                    self.stepped = false;
                }
            }
            if self.role == Role::Follower && Instant::now() >= self.suppress_until {
                if let Some((seconds, offset, delay)) = measurement(&line) {
                    // LinuxPTP free-running mode can print a zero placeholder
                    // before it has a delay response. It cannot qualify acquisition.
                    if !seconds.is_finite()
                        || delay.unsigned_abs() > 1_000_000_000
                        || (!self.stepped && offset == 0 && delay == 0)
                    {
                        continue;
                    }
                    self.cursor += 1;
                    self.last_sample = Instant::now();
                    if !self.stepped {
                        self.stepped = true;
                        if self.step_limit > 0 && offset.unsigned_abs() > self.step_limit as u64 {
                            let Some(step) = offset.checked_neg() else {
                                continue;
                            };
                            if step.unsigned_abs() > 86_400_000_000_000 {
                                self.fault=Some("PTP epoch differs by over a day. Set the adapter clock reference first.".into());
                                continue;
                            }
                            if self.clock.pps_active() {
                                self.fault = Some(
                                    "Disable PPS before allowing a startup clock step.".into(),
                                );
                                continue;
                            }
                            match self.clock.step(step) {
                                Ok(()) => {
                                    self.suppress_until = Instant::now() + Duration::from_secs(2);
                                    self.latest = None;
                                }
                                Err(e) => self.fault = Some(format!("PHC step failed: {e}")),
                            }
                            continue;
                        }
                    }
                    self.latest = Some(
                        json!({"id":self.cursor,"seconds":seconds,"offsetNs":offset,"pathDelayNs":delay}),
                    );
                }
            }
        }
        match self.child.try_wait() {
            Ok(Some(status)) => {
                self.fault = Some(format!(
                    "ptp4l exited ({status}). Check interface, privileges and link."
                ))
            }
            Err(error) => self.fault = Some(error.to_string()),
            _ => {}
        }
        if read(
            PathBuf::from("/sys/class/net")
                .join(&self.adapter)
                .join("carrier"),
        )
        .as_deref()
            != Some("1")
        {
            self.fault = Some("Ethernet link lost.".into());
        }
    }

    fn collect_grandmaster_stats(&mut self) {
        if let Some(reader) = &self.stats_reader {
            match reader.try_recv() {
                Ok(stats) => {
                    self.stats = stats;
                    self.stats_reader = None;
                }
                Err(mpsc::TryRecvError::Disconnected) => self.stats_reader = None,
                Err(mpsc::TryRecvError::Empty) => {}
            }
        }
        let now = Instant::now();
        if self.role != Role::Grandmaster || self.stats_reader.is_some() || now < self.next_stats {
            return;
        }
        self.next_stats = now + Duration::from_secs(2);
        let local = self.observe.with_extension("client.socket");
        let remote = self.observe.clone();
        let executable = self.pmc.clone();
        let domain = self.domain.to_string();
        let (sender, reader) = mpsc::sync_channel(1);
        self.stats_reader = Some(reader);
        std::thread::spawn(move || {
            let result = Command::new(executable)
                .args(["-u", "-b", "0", "-d", &domain, "-s"])
                .arg(remote)
                .arg("-i")
                .arg(&local)
                .arg("GET PORT_STATS_NP")
                .output();
            let _ = fs::remove_file(local);
            if let Ok(out) = result {
                let mut stats = json!({});
                for line in String::from_utf8_lossy(&out.stdout).lines() {
                    let mut words = line.split_whitespace();
                    let tag = match words.next() {
                        Some("tx_Follow_Up") => "syncSent",
                        Some("tx_Delay_Resp") => "delayResponses",
                        _ => continue,
                    };
                    if let Some(value) = words.next().and_then(|value| value.parse::<u64>().ok()) {
                        stats[tag] = json!(value);
                    }
                }
                let _ = sender.send(stats);
            }
        });
    }

    fn status(&mut self) -> Result<Value, String> {
        self.collect_grandmaster_stats();
        self.expires = Instant::now() + LEASE;
        let recent = self.last_sample.elapsed() <= Duration::from_secs(3);
        Ok(json!({
            "active":true,"session":self.id,"role":self.role.label(),"generation":self.generation,
            "sample":if recent { self.latest.clone() } else { None },
            "ppsActive":self.clock.pps_active(),"ppsEvents":self.clock.events().map_err(system_error)?,
            "syncSent":self.stats["syncSent"],"delayResponses":self.stats["delayResponses"],
        }))
    }

    fn correct(&mut self, args: &Value) -> Result<Value, String> {
        let id = args["id"].as_u64().ok_or("Missing measurement.")?;
        let ppb = args["ppb"]
            .as_i64()
            .filter(|n| n.unsigned_abs() <= 100_000)
            .ok_or("Invalid frequency correction.")?;
        if self.role != Role::Follower
            || self.latest.as_ref().and_then(|v| v["id"].as_u64()) != Some(id)
            || id <= self.last_applied
            || self.last_sample.elapsed() > Duration::from_secs(3)
        {
            return Err("The PTP measurement expired before correction.".into());
        }
        let effective = self.clock.set_frequency(ppb).map_err(system_error)?;
        self.last_applied = id;
        Ok(json!({"ppb":ppb,"effectivePpb":effective}))
    }

    fn pps(&mut self, args: &Value) -> Result<Value, String> {
        let mode = args["mode"].as_str().ok_or("Choose a PPS mode.")?;
        if mode == "off" {
            self.clock.disable_pps().map_err(system_error)?;
        } else {
            let function = match mode {
                "input" => 1,
                "output" => 2,
                _ => return Err("Invalid PPS mode.".into()),
            };
            let index = args["pin"]
                .as_u64()
                .and_then(|n| u32::try_from(n).ok())
                .ok_or("Select a PPS pin.")?;
            let channel = args["channel"]
                .as_u64()
                .and_then(|n| u32::try_from(n).ok())
                .ok_or("Select a PPS channel.")?;
            let width = match args["widthNs"].as_u64() {
                Some(n) if function == 2 && (1..1_000_000_000).contains(&n) => Some(n as u32),
                None => None,
                _ => return Err("Pulse width must be less than one second.".into()),
            };
            if args["edge"]
                .as_str()
                .is_some_and(|v| !matches!(v, "rising" | "falling" | "both"))
            {
                return Err("Invalid PPS edge.".into());
            }
            self.clock
                .configure_pps(
                    index,
                    channel,
                    function,
                    match args["edge"].as_str() {
                        Some("falling") => 4,
                        Some("both") => 6,
                        _ => 2,
                    },
                    width,
                )
                .map_err(system_error)?;
        }
        Ok(json!({"ppsActive":self.clock.pps_active()}))
    }
}

impl Drop for Run {
    fn drop(&mut self) {
        let _ = self.child.kill();
        let _ = self.child.wait();
        for path in [&self.config, &self.control, &self.observe] {
            let _ = fs::remove_file(path);
        }
        // The PHC descriptor restores PPS and the initial frequency on drop.
    }
}

#[derive(Default)]
struct Session {
    run: Option<Run>,
    stopped: Option<String>,
}
impl Session {
    fn tick(&mut self) {
        if let Some(run) = self.run.as_mut() {
            run.tick();
            if let Some(reason) = run.fault.take().or_else(|| {
                (Instant::now() > run.expires).then(|| "TimeNIC session expired.".into())
            }) {
                self.stopped = Some(reason);
                self.run = None;
            }
        }
    }

    fn dispatch(
        &mut self,
        method: &str,
        args: &Value,
        root: &Path,
        executable: &Path,
    ) -> Result<Value, String> {
        match method {
            "timeNICAdapters" => adapters(),
            "timeNICStart" => {
                if self.run.is_some() {
                    return Err("Stop the active TimeNIC session first.".into());
                }
                self.run = Some(Run::start(args, root, executable)?);
                self.stopped = None;
                self.run.as_mut().unwrap().status()
            }
            "timeNICStatus" if self.run.is_none() => {
                Ok(json!({"active":false,"error":self.stopped}))
            }
            "timeNICStop" if self.run.is_none() => Ok(json!({"active":false})),
            _ => {
                let run = self.run.as_mut().ok_or("No TimeNIC session is running.")?;
                if args["session"].as_str() != Some(&run.id) {
                    return Err("TimeNIC session changed.".into());
                }
                match method {
                    "timeNICStatus" => run.status(),
                    "timeNICCorrect" => run.correct(args),
                    "timeNICPPS" => run.pps(args),
                    "timeNICStop" => {
                        self.run = None;
                        Ok(json!({"active":false}))
                    }
                    _ => Err("Unknown TimeNIC request.".into()),
                }
            }
        }
    }
}

fn uid(stream: &UnixStream) -> std::io::Result<u32> {
    let mut credentials = libc::ucred {
        pid: 0,
        uid: 0,
        gid: 0,
    };
    let mut len = std::mem::size_of::<libc::ucred>() as libc::socklen_t;
    let result = unsafe {
        libc::getsockopt(
            stream.as_raw_fd(),
            libc::SOL_SOCKET,
            libc::SO_PEERCRED,
            (&mut credentials as *mut libc::ucred).cast(),
            &mut len,
        )
    };
    if result == -1 {
        Err(std::io::Error::last_os_error())
    } else {
        Ok(credentials.uid)
    }
}

pub fn serve() -> Result<(), Box<dyn std::error::Error>> {
    let mut args = std::env::args_os().skip(1);
    let (root, allowed, executable) = if let Some(snap) = std::env::var_os("SNAP") {
        let common = std::env::var_os("SNAP_COMMON").ok_or("SNAP_COMMON is missing.")?;
        let configured = Command::new("/usr/bin/snapctl")
            .args(["get", "timenic.uid"])
            .output()?;
        let uid = String::from_utf8(configured.stdout)?
            .trim()
            .parse::<u32>()
            .unwrap_or(0);
        (
            PathBuf::from(common),
            uid,
            PathBuf::from(snap).join("usr/sbin/ptp4l"),
        )
    } else {
        let dir = args.next().unwrap_or_else(|| "/run/timecard-stick".into());
        let allowed = args
            .next()
            .ok_or("Usage: timecard-timenic DIRECTORY ALLOWED_UID")?
            .to_string_lossy()
            .parse::<u32>()?;
        (PathBuf::from(dir), allowed, "/usr/sbin/ptp4l".into())
    };
    if unsafe { libc::geteuid() } != 0 {
        return Err("The TimeNIC clock service must run as a system service.".into());
    }
    if root
        .as_os_str()
        .as_encoded_bytes()
        .iter()
        .any(|ch| ch.is_ascii_whitespace())
        || root.as_os_str().len() > 70
        || !root.is_absolute()
    {
        return Err("Invalid TimeNIC socket directory.".into());
    }
    if std::env::var_os("SNAP").is_none() && !root.starts_with("/run") {
        return Err("The standalone TimeNIC service uses a directory under /run.".into());
    }
    fs::create_dir_all(&root)?;
    let metadata = fs::symlink_metadata(&root)?;
    if !metadata.is_dir()
        || metadata.uid() != 0
        || metadata.mode() & 0o022 != 0
        || root.canonicalize()? != root
    {
        return Err(
            "TimeNIC needs a root-owned runtime directory protected from other users.".into(),
        );
    }
    let lock = OpenOptions::new()
        .read(true)
        .write(true)
        .create(true)
        .truncate(false)
        .open(root.join("timenic.lock"))?;
    if unsafe { libc::flock(lock.as_raw_fd(), libc::LOCK_EX | libc::LOCK_NB) } == -1 {
        return Err("TimeNIC is already running.".into());
    }
    let socket = root.join("timenic.sock");
    if let Ok(metadata) = fs::symlink_metadata(&socket) {
        if !metadata.file_type().is_socket() {
            return Err("TimeNIC socket path is occupied.".into());
        }
        fs::remove_file(&socket)?;
    }
    let listener = UnixListener::bind(&socket)?;
    if std::env::var_os("SNAP").is_some() {
        // Strict confinement disallows chown to a desktop UID. Authenticate
        // every connection with SO_PEERCRED before accepting any requests.
        fs::set_permissions(&socket, fs::Permissions::from_mode(0o666))?;
    } else {
        let name = std::ffi::CString::new(socket.as_os_str().as_encoded_bytes())?;
        if unsafe { libc::chown(name.as_ptr(), allowed, u32::MAX) } == -1 {
            return Err(std::io::Error::last_os_error().into());
        }
        fs::set_permissions(&socket, fs::Permissions::from_mode(0o600))?;
    }
    listener.set_nonblocking(true)?;
    unsafe {
        libc::signal(libc::SIGTERM, shutdown as *const () as libc::sighandler_t);
        libc::signal(libc::SIGINT, shutdown as *const () as libc::sighandler_t);
    }
    let mut session = Session::default();
    while !SHUTDOWN.load(Ordering::Relaxed) {
        session.tick();
        match listener.accept() {
            Ok((mut stream, _)) => {
                if !matches!(uid(&stream),Ok(user) if user==allowed || user==0) {
                    continue;
                }
                let timeout = Some(Duration::from_millis(200));
                let _ = stream.set_read_timeout(timeout);
                let _ = stream.set_write_timeout(timeout);
                let result = (|| {
                    let mut line = String::new();
                    BufReader::new((&mut stream).take(4096))
                        .read_line(&mut line)
                        .map_err(system_error)?;
                    if !line.ends_with('\n') {
                        return Err("Incomplete TimeNIC request.".into());
                    }
                    let request: Value =
                        serde_json::from_str(&line).map_err(|_| "Invalid TimeNIC JSON.")?;
                    session.dispatch(
                        request["method"]
                            .as_str()
                            .ok_or("Invalid TimeNIC method.")?,
                        &request["args"],
                        &root,
                        &executable,
                    )
                })();
                let response = match result {
                    Ok(value) => json!({"value":value}),
                    Err(error) => json!({"error":error}),
                };
                let _ = writeln!(stream, "{response}");
            }
            Err(e) if e.kind() == std::io::ErrorKind::WouldBlock => std::thread::sleep(POLL),
            Err(e) => return Err(e.into()),
        }
    }
    drop(session);
    fs::remove_file(socket)?;
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn linuxptp_role_and_offset() {
        assert!(role_from_log("ptp4l[52.1]: port 1 (eno2): LISTENING to MASTER on ANNOUNCE_RECEIPT_TIMEOUT_EXPIRES")==Some(Role::Grandmaster));
        assert!(
            role_from_log("ptp4l[55.1]: port 1 (eno2): LISTENING to UNCALIBRATED on RS_SLAVE")
                == Some(Role::Follower)
        );
        assert_eq!(
            measurement("ptp4l[55.112]: master offset     -250 s0 freq  +120 path delay       142"),
            Some((55.112, -250, 142))
        );
    }
}
