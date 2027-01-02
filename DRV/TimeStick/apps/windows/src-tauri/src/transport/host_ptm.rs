use super::clock;
use serde_json::{json, Value};
use std::{ffi::c_void, ptr::NonNull};
use windows::core::GUID;

#[derive(Default)]
#[repr(C)]
struct Observation {
    qpc: i64,
    frequency: i64,
    microframe: u32,
    accuracy: u32,
    generation: u32,
}
extern "C" {
    fn ispcs_ptm_open(container: *const GUID, out: *mut *mut c_void) -> u32;
    fn ispcs_ptm_counter() -> i64;
    fn ispcs_ptm_observe(handle: *mut c_void, out: *mut Observation) -> u32;
    fn ispcs_ptm_close(handle: *mut c_void);
}
pub struct Tracker(NonNull<c_void>);
// The owning Transport mutex serializes reads and closure across Tauri worker threads.
unsafe impl Send for Tracker {}
impl Drop for Tracker {
    fn drop(&mut self) {
        unsafe { ispcs_ptm_close(self.0.as_ptr()) };
    }
}
impl Tracker {
    pub fn open(container: &GUID) -> Result<Self, String> {
        let mut handle = std::ptr::null_mut();
        let err = unsafe { ispcs_ptm_open(container, &mut handle) };
        if err != 0 {
            return Err(format!(
                "Windows USB time synchronization is unavailable (error {err})."
            ));
        }
        Ok(Self(
            NonNull::new(handle).ok_or("USB time tracking returned no handle.")?,
        ))
    }
    pub fn observe(&self) -> Result<Value, String> {
        let mut o = Observation::default();
        let err = unsafe { ispcs_ptm_observe(self.0.as_ptr(), &mut o) };
        if err != 0 {
            return Err(format!(
                "Windows lost its USB time reference (error {err})."
            ));
        }
        // The driver timestamps the frame during the IOCTL. Correlate QPC
        // with the app clock separately so IOCTL latency cannot shift it.
        let before = clock::now();
        let now_qpc = unsafe { ispcs_ptm_counter() };
        let after = clock::now();
        if now_qpc <= 0 || o.frequency <= 0 || after - before > 2_000_000 {
            return Err(
                "Could not correlate the Windows performance counter with the app clock.".into(),
            );
        }
        let delta =
            (i128::from(o.qpc) - i128::from(now_qpc)) * 1_000_000_000 / i128::from(o.frequency);
        if !(-250_000_000..=250_000).contains(&delta) {
            return Err("Windows USB clock reference is stale.".into());
        }
        let reference = i128::from(before + (after - before) / 2) + delta;
        Ok(
            json!({"frame":o.microframe,"reference":reference.to_string(),"observed":after.to_string(),
            "uncertainty":(after-before)/2+125_000*u64::from(o.accuracy.max(1)), "generation":o.generation}),
        )
    }
}
