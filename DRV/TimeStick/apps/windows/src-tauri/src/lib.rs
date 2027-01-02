#[cfg(any(windows, target_os = "linux"))]
mod nic;
mod policy;
mod storage;
mod transport;
use serde_json::Value;
use std::sync::{Arc, Mutex};
#[cfg(feature = "bench")]
pub use storage::dispatch as bench_storage;
use tauri::Manager;
#[cfg(feature = "bench")]
pub use transport::Transport as BenchTransport;

#[tauri::command]
async fn timestick(
    window: tauri::WebviewWindow,
    state: tauri::State<'_, Arc<Mutex<transport::Transport>>>,
    method: String,
    argument: String,
) -> Result<String, String> {
    let url = window.url().map_err(|e| e.to_string())?;
    if window.label() != "main"
        || !((url.scheme() == "tauri" && url.host_str() == Some("localhost"))
            || (["http", "https"].contains(&url.scheme())
                && url.host_str() == Some("tauri.localhost")))
    {
        return Err("Native access requires the installed local application.".into());
    }
    if argument.len() > 18 * 1024 * 1024 {
        return Err("Native request exceeds size limit.".into());
    }
    let args: Value = serde_json::from_str(&argument).map_err(|e| e.to_string())?;
    let store = window
        .app_handle()
        .path()
        .app_data_dir()
        .map_err(|e| e.to_string())?;
    let transport = state.inner().clone();
    tauri::async_runtime::spawn_blocking(move || {
        #[cfg(any(windows, target_os = "linux"))]
        if method.starts_with("timeNIC") {
            return nic::dispatch(&method, &args).map(|value| value.to_string());
        }
        if let Some(value) = storage::dispatch(&store, &method, &args)? {
            return Ok(value.to_string());
        }
        transport
            .lock()
            .map_err(|_| "USB state unavailable")?
            .dispatch(&method, &args)
            .map(|v| v.to_string())
    })
    .await
    .map_err(|e| e.to_string())?
}
pub fn run() {
    let state = Arc::new(Mutex::new(transport::Transport::new()));
    let watchdog = state.clone();
    std::thread::spawn(move || loop {
        std::thread::sleep(std::time::Duration::from_millis(500));
        if let Ok(mut t) = watchdog.lock() {
            t.watchdog();
        }
    });
    let shutdown = state.clone();
    tauri::Builder::default()
        .manage(state)
        .invoke_handler(tauri::generate_handler![timestick])
        .on_window_event(move |_, event| {
            if matches!(
                event,
                tauri::WindowEvent::CloseRequested { .. } | tauri::WindowEvent::Destroyed
            ) {
                if let Ok(mut t) = shutdown.lock() {
                    t.close();
                }
            }
        })
        .run(tauri::generate_context!())
        .expect("Time Stick workspace could not start");
}
