use super::Inbox;
use std::{
    sync::{Arc, Mutex, OnceLock},
    time::{Duration, Instant},
};
use windows::{
    core::{Interface, RuntimeType, HSTRING},
    Devices::{
        Enumeration::{DeviceInformation, DeviceInformationKind},
        Midi::{MidiInPort, MidiMessageReceivedEventArgs, MidiOutPort},
    },
    Foundation::{IPropertyValue, TypedEventHandler},
    Storage::Streams::{DataReader, DataWriter},
    Win32::System::Com::CoIncrementMTAUsage,
    Win32::System::WinRT::{RoInitialize, RoUninitialize, RO_INIT_MULTITHREADED},
};
use windows_collections::IIterable;
pub struct Device {
    pub container: windows::core::GUID,
    pub name: String,
    pub serial: Option<String>,
    pub input: HSTRING,
    pub output: HSTRING,
}
struct Apartment;
impl Apartment {
    fn new() -> windows::core::Result<Self> {
        // WinRT caches agile MIDI factories across calls. Keep the process MTA
        // alive when the last temporary scan or send thread leaves it.
        static PROCESS_MTA: OnceLock<windows::core::Result<usize>> = OnceLock::new();
        PROCESS_MTA
            .get_or_init(|| unsafe { CoIncrementMTAUsage().map(|cookie| cookie.0 as usize) })
            .as_ref()
            .map_err(Clone::clone)?;
        unsafe { RoInitialize(RO_INIT_MULTITHREADED)? };
        Ok(Self)
    }
}
impl Drop for Apartment {
    fn drop(&mut self) {
        unsafe { RoUninitialize() }
    }
}
fn bounded<T: RuntimeType>(op: windows_future::IAsyncOperation<T>) -> windows::core::Result<T> {
    let start = Instant::now();
    while op.Status()?.0 == 0 {
        if start.elapsed() > Duration::from_secs(5) {
            let _ = op.Cancel();
            return Err(windows::core::Error::from_hresult(windows::core::HRESULT(
                0x800705b4u32 as i32,
            )));
        }
        std::thread::sleep(Duration::from_millis(10));
    }
    op.GetResults()
}
fn container_id(device: &DeviceInformation) -> Option<windows::core::GUID> {
    let property = device
        .Properties()
        .ok()?
        .Lookup(&HSTRING::from("System.Devices.ContainerId"))
        .ok()?;
    let guid = property.cast::<IPropertyValue>().ok()?.GetGuid().ok()?;
    (guid != windows::core::GUID::zeroed()).then_some(guid)
}

fn usb_containers() -> windows::core::Result<Vec<(windows::core::GUID, String)>> {
    let props: IIterable<HSTRING> = vec![HSTRING::from("System.Devices.ContainerId")].into();
    let found = bounded(
        DeviceInformation::FindAllAsyncWithKindAqsFilterAndAdditionalProperties(
            &HSTRING::new(),
            &props,
            DeviceInformationKind::Device,
        )?,
    )?;
    let mut result = vec![];
    for device in found {
        let id = device.Id()?.to_string().to_ascii_uppercase();
        if let Some(serial) = id.strip_prefix("USB\\VID_0B95&PID_1790\\") {
            if matches!(serial.len(), 8 | 14) && serial.bytes().all(|v| v.is_ascii_hexdigit()) {
                if let Some(container) = container_id(&device) {
                    result.push((container, serial.to_owned()));
                }
            }
        }
    }
    Ok(result)
}
fn ports(
    selector: HSTRING,
    containers: &[(windows::core::GUID, String)],
) -> windows::core::Result<Vec<(windows::core::GUID, HSTRING, String)>> {
    let properties: IIterable<HSTRING> = vec![
        HSTRING::from("System.Devices.ContainerId"),
        HSTRING::from("System.Devices.DeviceInstanceId"),
    ]
    .into();
    let found = bounded(
        DeviceInformation::FindAllAsyncAqsFilterAndAdditionalProperties(&selector, &properties)?,
    )?;
    let mut out = vec![];
    for d in found {
        let id = d.Id()?;
        let values = d.Properties()?;
        let instance = values
            .Lookup(&HSTRING::from("System.Devices.DeviceInstanceId"))
            .and_then(|v| v.cast::<IPropertyValue>())
            .and_then(|v| v.GetString())
            .map(|s| s.to_string())
            .unwrap_or_default();
        let Some(container) = container_id(&d) else {
            continue;
        };
        // WinRT can expose a software MIDI endpoint for a physical USB container.
        let direct = [id.to_string(), instance].iter().any(|id| {
            let id = id.to_ascii_uppercase();
            id.contains(r"USB#VID_0B95&PID_1790") || id.starts_with(r"USB\VID_0B95&PID_1790")
        });
        if !direct && !containers.iter().any(|(id, _)| *id == container) {
            continue;
        }
        out.push((container, id, d.Name()?.to_string()));
    }
    Ok(out)
}
pub fn devices() -> Result<Vec<Device>, String> {
    let run = || -> windows::core::Result<Vec<Device>> {
        let _apartment = Apartment::new()?;
        let containers = usb_containers()?;
        let input = ports(MidiInPort::GetDeviceSelector()?, &containers)?;
        let output = ports(MidiOutPort::GetDeviceSelector()?, &containers)?;
        let mut devices = vec![];
        for (container, id, name) in &input {
            // Reject ambiguous multiple-port containers rather than pairing by friendly name.
            if input.iter().filter(|x| &x.0 == container).count() != 1 {
                continue;
            }
            let peers = output
                .iter()
                .filter(|x| &x.0 == container)
                .collect::<Vec<_>>();
            if peers.len() == 1 {
                let mut matching = containers.iter().filter(|(id, _)| id == container);
                let serial = matching.next().and_then(|row| {
                    matching.next().is_none().then(|| row.1.clone())
                });
                let name = serial.as_ref().map_or_else(|| name.clone(), |serial| format!("{name} ({serial})"));
                devices.push(Device {
                    container: *container,
                    name,
                    serial,
                    input: id.clone(),
                    output: peers[0].1.clone(),
                });
            }
        }
        Ok(devices)
    };
    run().map_err(|e| e.to_string())
}
pub struct Connection {
    pub container: windows::core::GUID,
    input: MidiInPort,
    output: MidiOutPort,
    token: i64,
}
impl Connection {
    pub fn open(d: &Device, inbox: Arc<Mutex<Inbox>>) -> Result<Self, String> {
        let run = || -> windows::core::Result<Self> {
            let _apartment = Apartment::new()?;
            let input = bounded(MidiInPort::FromIdAsync(&d.input)?)?;
            let output: MidiOutPort =
                match bounded(MidiOutPort::FromIdAsync(&d.output)?).and_then(|p| p.cast()) {
                    Ok(v) => v,
                    Err(e) => {
                        let _ = input.Close();
                        return Err(e);
                    }
                };
            let handler = TypedEventHandler::<MidiInPort, MidiMessageReceivedEventArgs>::new(
                move |_, args| {
                    let arrived = super::clock::now();
                    if let Some(args) = args.as_ref() {
                        let buffer = args.Message()?.RawData()?;
                        let size = buffer.Length()? as usize;
                        let mut q = inbox.lock().map_err(|_| {
                            windows::core::Error::from_hresult(windows::core::HRESULT(
                                0x80004005u32 as i32,
                            ))
                        })?;
                        if size > 65536 || q.bytes + size > 65536 || q.chunks.len() >= 256 {
                            q.overflow = true;
                            return Ok(());
                        }
                        let reader = DataReader::FromBuffer(&buffer)?;
                        let mut bytes = vec![0; size];
                        reader.ReadBytes(&mut bytes)?;
                        q.firmware.feed(&bytes);
                        if let Some(capture) = q.capture.as_mut() {
                            capture.feed(&bytes, arrived);
                        }
                        q.bytes += size;
                        q.chunks.push_back(bytes);
                    }
                    Ok(())
                },
            );
            let token = match input.MessageReceived(&handler) {
                Ok(v) => v,
                Err(e) => {
                    let _ = input.Close();
                    let _ = output.Close();
                    return Err(e);
                }
            };
            Ok(Self {
                container: d.container,
                input,
                output,
                token,
            })
        };
        run().map_err(|e| e.to_string())
    }
    pub fn send(&self, b: &[u8]) -> Result<(), String> {
        let run = || -> windows::core::Result<()> {
            let _apartment = Apartment::new()?;
            let writer = DataWriter::new()?;
            // The Windows MIDI class path can leave a short timing command
            // unanswered after a long clock adjustment. A MIDI real-time byte
            // before EOX fills the final three-byte USB-MIDI event. The V3
            // parser ignores this interleaved byte, preserving payload and CRC.
            if b.len() == 56 && matches!(b.get(5..7), Some([3, 32] | [6, 64])) {
                writer.WriteBytes(&b[..55])?;
                writer.WriteBytes(&[0xf8, 0xf7])?;
            } else {
                writer.WriteBytes(b)?;
            }
            self.output.SendBuffer(&writer.DetachBuffer()?)
        };
        run().map_err(|e| e.to_string())
    }
    pub fn close(self) {
        let _apartment = Apartment::new();
        let _ = self.input.RemoveMessageReceived(self.token);
        let _ = self.input.Close();
        let _ = self.output.Close();
    }
}
