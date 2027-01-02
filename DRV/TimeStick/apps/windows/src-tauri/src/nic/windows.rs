use serde_json::{json, Value};
use std::{
    ffi::{c_char, c_int, c_void, CStr},
    sync::{Mutex, OnceLock},
    time::{Duration, Instant},
};

type AdapterCallback =
    unsafe extern "C" fn(*mut c_void, u64, *const c_char, c_int, c_int, c_int, c_int);

#[derive(Default)]
#[repr(C)]
struct Snapshot {
    generation: u64,
    id: u64,
    sent: u64,
    responses: u64,
    offset: i64,
    delay: i64,
    seconds: f64,
    role: u32,
    fresh: u32,
}

extern "C" {
    fn timenic_windows_adapters(
        context: *mut c_void,
        callback: AdapterCallback,
        error: *mut c_char,
        length: usize,
    ) -> c_int;
    fn timenic_windows_start(
        luid: u64,
        role: u32,
        domain: u32,
        tai: u32,
        step: i64,
        error: *mut c_char,
        length: usize,
    ) -> *mut c_void;
    fn timenic_windows_tick(
        handle: *mut c_void,
        state: *mut Snapshot,
        error: *mut c_char,
        length: usize,
    ) -> c_int;
    fn timenic_windows_correct(
        handle: *mut c_void,
        id: u64,
        ppb: i64,
        error: *mut c_char,
        length: usize,
    ) -> c_int;
    fn timenic_windows_close(handle: *mut c_void);
}

fn native_error(error: &[c_char]) -> String {
    unsafe { CStr::from_ptr(error.as_ptr()) }
        .to_string_lossy()
        .into_owned()
}

unsafe extern "C" fn adapter(
    context: *mut c_void,
    luid: u64,
    label: *const c_char,
    up: c_int,
    ip: c_int,
    supported: c_int,
    active: c_int,
) {
    let rows = &mut *context.cast::<Vec<Value>>();
    let label = CStr::from_ptr(label).to_string_lossy();
    let reason = match (active, supported, ip) {
        (0, 0, _) => Some("Driver does not expose usable PTP hardware timestamps."),
        (0, _, _) => Some("Hardware timestamping is supported but inactive."),
        (_, _, 0) => Some("Assign an IPv4 address on the PTP link."),
        _ => None,
    };
    rows.push(json!({
        "id":luid.to_string(),"label":label,"up":up != 0,"canRun":active != 0 && ip != 0,
        "clock":"Time Card Studio clock","timestampSource":if active != 0 {"Hardware timestamps"} else {"Hardware timestamps unavailable"},
        "maxPpb":100_000,"pins":[],"ppsInputs":0,"ppsOutputs":0,"reason":reason,
    }));
}

fn adapters() -> Result<Value, String> {
    let mut rows = Vec::new();
    let mut error = [0; 256];
    let rc = unsafe {
        timenic_windows_adapters(
            (&mut rows as *mut Vec<Value>).cast(),
            adapter,
            error.as_mut_ptr(),
            error.len(),
        )
    };
    if rc != 0 {
        Err(native_error(&error))
    } else {
        Ok(json!(rows))
    }
}

struct Run {
    handle: *mut c_void,
    id: String,
    expires: Instant,
    last_correction: u64,
    sample: Snapshot,
}

// Winsock sockets may be used across threads. All accesses to the C++ object
// are serialized by SESSION, including destruction.
unsafe impl Send for Run {}

impl Drop for Run {
    fn drop(&mut self) {
        unsafe { timenic_windows_close(self.handle) }
    }
}

const LEASE: Duration = Duration::from_secs(6);

impl Run {
    fn start(args: &Value) -> Result<Self, String> {
        if args["transport"] != "udp4" {
            return Err("Windows TimeNIC supports IPv4 multicast.".into());
        }
        let luid = args["adapter"]
            .as_str()
            .and_then(|s| s.parse::<u64>().ok())
            .ok_or("Select an Ethernet adapter.")?;
        let role = match args["role"].as_str() {
            Some("automatic") => 0,
            Some("follower") => 1,
            Some("grandmaster") => 2,
            _ => return Err("Choose a PTP role.".into()),
        };
        let domain = args["domain"]
            .as_u64()
            .filter(|n| *n <= 255)
            .ok_or("PTP domain must be 0 to 255.")?;
        let tai = args["taiOffset"]
            .as_u64()
            .filter(|n| *n <= 100)
            .ok_or("Invalid TAI offset.")?;
        let step = args["stepThresholdNs"]
            .as_i64()
            .filter(|n| (0..=1_000_000).contains(n))
            .ok_or("Invalid startup step threshold.")?;
        let mut error = [0; 256];
        let handle = unsafe {
            timenic_windows_start(
                luid,
                role,
                domain as u32,
                tai as u32,
                step,
                error.as_mut_ptr(),
                error.len(),
            )
        };
        if handle.is_null() {
            return Err(native_error(&error));
        }
        Ok(Self {
            handle,
            id: uuid::Uuid::new_v4().to_string(),
            expires: Instant::now() + LEASE,
            last_correction: 0,
            sample: Snapshot::default(),
        })
    }

    fn tick(&mut self) -> Result<(), String> {
        if Instant::now() > self.expires {
            return Err("TimeNIC session expired.".into());
        }
        let mut error = [0; 256];
        let rc = unsafe {
            timenic_windows_tick(
                self.handle,
                &mut self.sample,
                error.as_mut_ptr(),
                error.len(),
            )
        };
        if rc == 0 {
            Ok(())
        } else {
            Err(native_error(&error))
        }
    }

    fn status(&mut self) -> Value {
        self.expires = Instant::now() + LEASE;
        let s = &self.sample;
        let role = match s.role {
            1 => "follower",
            2 => "grandmaster",
            _ => "waiting",
        };
        let sample = (s.fresh != 0).then(
            || json!({"id":s.id,"seconds":s.seconds,"offsetNs":s.offset,"pathDelayNs":s.delay}),
        );
        json!({"active":true,"session":self.id,"generation":s.generation,"role":role,
            "sample":sample,"syncSent":s.sent,"delayResponses":s.responses,"ppsActive":false,"ppsEvents":[]})
    }

    fn correct(&mut self, args: &Value) -> Result<Value, String> {
        let id = args["id"]
            .as_u64()
            .filter(|n| *n > self.last_correction)
            .ok_or("Correction was already applied.")?;
        let ppb = args["ppb"]
            .as_i64()
            .filter(|n| n.unsigned_abs() <= 100_000)
            .ok_or("Invalid frequency correction.")?;
        let mut error = [0; 256];
        let result = unsafe {
            timenic_windows_correct(self.handle, id, ppb, error.as_mut_ptr(), error.len())
        };
        if result != 0 {
            return Err(native_error(&error));
        }
        self.last_correction = id;
        Ok(json!({"ppb":ppb,"effectivePpb":ppb}))
    }
}

#[derive(Default)]
struct Session {
    run: Option<Run>,
    error: Option<String>,
}

static SESSION: OnceLock<Mutex<Session>> = OnceLock::new();

pub fn dispatch(method: &str, args: &Value) -> Result<Value, String> {
    if method == "timeNICAdapters" {
        return adapters();
    }
    let session = SESSION.get_or_init(|| {
        std::thread::spawn(|| loop {
            std::thread::sleep(Duration::from_millis(5));
            if let Some(Ok(mut state)) = SESSION.get().map(Mutex::lock) {
                if let Some(Err(error)) = state.run.as_mut().map(Run::tick) {
                    state.error = Some(error);
                    state.run = None;
                }
            }
        });
        Mutex::new(Session::default())
    });
    let mut state = session
        .lock()
        .map_err(|_| "TimeNIC session is unavailable.")?;
    if method == "timeNICStart" {
        if state.run.is_some() {
            return Err("Stop the active TimeNIC session first.".into());
        }
        let mut run = Run::start(args)?;
        let status = run.status();
        state.run = Some(run);
        state.error = None;
        return Ok(status);
    }
    let Some(run) = state.run.as_mut() else {
        return match method {
            "timeNICStatus" | "timeNICStop" => Ok(json!({"active":false,"error":state.error})),
            _ => Err("No TimeNIC session is running.".into()),
        };
    };
    if args["session"].as_str() != Some(&run.id) {
        return Err("TimeNIC session changed.".into());
    }
    match method {
        "timeNICStatus" => Ok(run.status()),
        "timeNICCorrect" => run.correct(args),
        "timeNICStop" => {
            state.run = None;
            Ok(json!({"active":false}))
        }
        "timeNICPPS" => Err("Windows requires a vendor driver interface for physical PPS.".into()),
        _ => Err("Unknown TimeNIC request.".into()),
    }
}
