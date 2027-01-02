//! Persistent updates are authorized in native code against signed release bytes
//! and a fresh, correlated USB identity. Generic MIDI writes remain read-only.
use base64::{engine::general_purpose::STANDARD, Engine};
use ring::signature::{UnparsedPublicKey, RSA_PSS_2048_8192_SHA256};
use serde_json::{json, Value};
use sha2::{Digest, Sha256};
use std::time::{Duration, Instant};

const PUBLIC: &[u8] = include_bytes!(
    "../../../../mobile/modules/timestick-native/ios/FactoryFirmware/persistent-public.der"
);
const DOMAIN: &[u8] = b"TimeStick firmware package v1\n";
const KEY: &str = "timestick-persistent-2026-01";
const ALGORITHM: &str = "rsa-pss-sha256-3072";
const ETHERNET_RECOVERY: &str = "7890ea8c56e0d8aa859edae74699490a89e3434646f72a87028fa8c5ec024fff";
const ETHERNET_TIMING: &str = "36c31cbe98223cfe495a80d1aa0e7c8b8b4b435b24f27af8be79958ef30380ce";
const STARTUP_PACKAGE: &str = "bde93def7272fb5835b8e7b80901c1af37d8db00aa71a8e38a8150471409caf1";
const RECOVERY: &str = "11eeb3dd2f65485ae1f6310938b7485b1a5c0ab5c1d2ca99c91e92ba935949d7";

struct BenchRecovery<'a> {
    serial: &'a str,
    mac: &'a str,
    digest: &'a str,
}

fn bench_recovery() -> Option<BenchRecovery<'static>> {
    #[cfg(all(debug_assertions, feature = "bench"))]
    {
        let mut fields = option_env!("ISPCS_TIMESTICK_BENCH_RECOVERY")?.split(',');
        let serial = fields.next()?;
        let mac = fields.next()?;
        let digest = fields.next()?;
        let is_hex = |byte| matches!(byte, b'0'..=b'9' | b'a'..=b'f');
        if fields.next().is_some()
            || serial.is_empty()
            || serial.len() > 32
            || !serial.bytes().all(|b| b.is_ascii_alphanumeric() || b"._-".contains(&b))
            || mac.len() != 17
            || !mac.bytes().enumerate().all(|(i, b)| {
                if i % 3 == 2 { b == b':' } else { is_hex(b) }
            })
            || digest.len() != 64
            || !digest.bytes().all(is_hex)
        {
            return None;
        }
        Some(BenchRecovery { serial, mac, digest })
    }
    #[cfg(not(all(debug_assertions, feature = "bench")))]
    {
        None
    }
}

pub fn bench_recovery_target() -> Value {
    bench_recovery().map_or(Value::Null, |target| {
        json!({"serial": target.serial, "mac": target.mac, "recoveryImageSHA256": target.digest})
    })
}
const FIELDS: &str = "schemaVersion packageId keyId signatureAlgorithm model chip hardwareRevision imageABI minimumUpdaterABI minimumBootloaderABI imageVersion releaseCounter payloadLength payloadSHA256 payloadKind recoveryProtocol channel minimumAppVersion releaseNotes";
fn hash(b: &[u8]) -> String {
    format!("{:x}", Sha256::digest(b))
}
fn uint(b: &[u8], at: usize, n: usize) -> usize {
    b[at..at + n]
        .iter()
        .enumerate()
        .fold(0, |v, (i, x)| v | (usize::from(*x) << (8 * i)))
}
fn hex(b: &[u8]) -> String {
    b.iter().map(|v| format!("{v:02x}")).collect()
}
fn text<'a>(a: &'a Value, k: &str) -> Result<&'a str, String> {
    a[k].as_str().ok_or(format!("Missing {k}"))
}
fn decode(s: &str, max: usize) -> Result<Vec<u8>, String> {
    if s.len() > max.div_ceil(3) * 4 {
        return Err("Firmware exceeds size limit.".into());
    }
    let b = STANDARD
        .decode(s)
        .map_err(|_| "Invalid firmware encoding")?;
    if b.len() > max || STANDARD.encode(&b) != s {
        return Err("Invalid firmware encoding.".into());
    }
    Ok(b)
}
fn uuid(s: &str) -> Result<uuid::Uuid, String> {
    let id = uuid::Uuid::parse_str(s).map_err(|_| "Invalid firmware identity")?;
    if id.is_nil() || id.to_string() != s.to_ascii_lowercase() {
        return Err("Invalid firmware identity.".into());
    }
    Ok(id)
}
fn version(s: &str) -> Result<Vec<u32>, String> {
    let v = s
        .split('.')
        .map(|v| {
            if v.is_empty()
                || v.len() > 5
                || !v.bytes().all(|b| b.is_ascii_digit())
                || (v.len() > 1 && v.starts_with('0'))
            {
                return Err("Invalid app version".to_owned());
            }
            v.parse().map_err(|_| "Invalid app version".to_owned())
        })
        .collect::<Result<Vec<u32>, String>>()?;
    if v.len() != 3 {
        return Err("Invalid app version".into());
    }
    Ok(v)
}
pub fn keys() -> Value {
    json!([{"keyId":KEY,"algorithm":ALGORITHM,"signatureBytes":384}])
}
fn verify_bytes(key: &str, algorithm: &str, message: &[u8], signature: &[u8]) -> bool {
    key == KEY
        && algorithm == ALGORITHM
        && signature.len() == 384
        && message.starts_with(DOMAIN)
        && (DOMAIN.len() + 1..=DOMAIN.len() + 2048).contains(&message.len())
        && PUBLIC.len() == 422
        && hash(PUBLIC) == "d78d4d386280e26081c21780bf06f796cd2e82c56a0024d6bfe006646dcd4aa5"
        && UnparsedPublicKey::new(&RSA_PSS_2048_8192_SHA256, &PUBLIC[24..])
            .verify(message, signature)
            .is_ok()
}
pub fn verify(a: &Value) -> bool {
    let run = || -> Result<bool, String> {
        Ok(verify_bytes(
            text(a, "keyId")?,
            text(a, "algorithm")?,
            &decode(text(a, "messageBase64")?, DOMAIN.len() + 2048)?,
            &decode(text(a, "signatureBase64")?, 384)?,
        ))
    };
    run().unwrap_or(false)
}
fn packet(wire: &[u8], response: bool) -> Option<Vec<u8>> {
    let b = super::policy::raw(wire).ok()?;
    if wire[5..7] != [4, 48]
        || b.len() < 36
        || &b[..4] != b"TUP1"
        || b[5] != u8::from(response)
        || b[28..32] != [0; 4]
        || uint(&b, 8, 4) == 0
        || b[12..28] == [0; 16]
    {
        return None;
    }
    let n = uint(&b, 6, 2);
    (n <= 384 && b.len() == n + 36 && crc32fast::hash(&b[..n + 32]) as usize == uint(&b, n + 32, 4))
        .then_some(b)
}
#[derive(Default)]
pub struct Capture {
    query: Option<Vec<u8>>,
    partial: Vec<u8>,
    info: Option<(Device, Instant)>,
}
impl Capture {
    pub fn sent(&mut self, wire: &[u8]) {
        self.info = None;
        self.query = packet(wire, false).filter(|r| r[4] == 1 && r.len() == 36);
    }
    pub fn feed(&mut self, bytes: &[u8]) {
        for &byte in bytes {
            match byte {
                248..=255 => continue,
                240 => {
                    self.partial.clear();
                    self.partial.push(byte);
                }
                _ if self.partial.is_empty() => (),
                247 => {
                    self.partial.push(byte);
                    if let (Some(raw), Some(q)) = (packet(&self.partial, true), self.query.as_ref())
                    {
                        if raw[4] == 1 && raw[8..28] == q[8..28] {
                            self.info = Device::parse(&raw[32..raw.len() - 4])
                                .ok()
                                .map(|d| (d, Instant::now()));
                            self.query = None;
                        }
                    }
                    self.partial.clear();
                }
                0..=127 if self.partial.len() < 847 => self.partial.push(byte),
                _ => self.partial.clear(),
            }
        }
    }
    fn fresh(&self) -> Result<&Device, String> {
        self.info
            .as_ref()
            .filter(|(_, at)| at.elapsed() <= Duration::from_secs(2))
            .map(|(d, _)| d)
            .ok_or("Refresh the connected Time Stick firmware status before continuing.".into())
    }
}
#[derive(Clone)]
struct Device {
    bytes: Vec<u8>,
    serial: String,
    mac: String,
    recovery: String,
}
impl Device {
    fn parse(b: &[u8]) -> Result<Self, String> {
        if b.len() != 278
            || uint(b, 0, 2) != 0
            || uint(b, 2, 2) != 2
            || uint(b, 4, 4) & !63 != 0
            || !(1..=98304).contains(&uint(b, 12, 4))
            || !(1..=256).contains(&uint(b, 16, 2))
            || !(1..=2048).contains(&uint(b, 18, 2))
            || b[20] > 2
            || b[21..24].iter().any(|x| *x > 1)
            || b[32] & 1 != 0
            || b[32..38] == [0; 6]
        {
            return Err("Invalid native firmware status.".into());
        }
        let token = |at: usize, n: usize| -> Result<String, String> {
            let s = &b[at..at + n];
            let end = s.iter().position(|x| *x == 0).unwrap_or(n);
            if end == 0
                || s[end..].iter().any(|x| *x != 0)
                || !s[..end]
                    .iter()
                    .all(|x| x.is_ascii_alphanumeric() || b"._-".contains(x))
            {
                return Err("Invalid device identity.".into());
            }
            Ok(String::from_utf8(s[..end].to_vec()).unwrap())
        };
        for (at, n, s) in [
            (70, 16, "TimeStick3"),
            (86, 16, "AX88279A"),
            (102, 16, "V3"),
            (118, 32, "tstk-rv32-app-v2"),
        ] {
            if token(at, n)? != s {
                return Err("Firmware hardware or ABI mismatch.".into());
            }
        }
        let serial = token(38, 32)?;
        let mac = b[32..38]
            .iter()
            .map(|v| format!("{v:02x}"))
            .collect::<Vec<_>>()
            .join(":");
        let recovery = hex(&b[246..278]);
        let ethernet = recovery == ETHERNET_RECOVERY && match uint(b, 28, 4) {
            72 => hex(&b[214..246]) == ETHERNET_TIMING,
            n => n > 72,
        };
        if recovery != RECOVERY && !ethernet && !bench_recovery().is_some_and(|target| {
            serial == target.serial && mac == target.mac && recovery == target.digest
        }) {
            return Err("Unsupported resident recovery.".into());
        }
        Ok(Self {
            bytes: b.to_vec(),
            serial,
            mac,
            recovery,
        })
    }
    fn idle(&self) -> bool {
        self.bytes[22..24] == [1, 1]
    }
    fn capacity(&self, updater: usize, boot: usize, manifest: usize) -> bool {
        let b = &self.bytes;
        uint(b, 8, 2) >= updater
            && uint(b, 10, 2) >= boot
            && uint(b, 12, 4) >= 98304
            && uint(b, 16, 2) >= 256
            && uint(b, 18, 2) >= manifest
    }
    fn confirmed(&self) -> usize {
        uint(&self.bytes, 28, 4)
    }
}
pub struct Authorization {
    token: String,
    owner: [u8; 16],
    device: Device,
    manifest: usize,
    auth: Vec<u8>,
    payload: Vec<u8>,
    payload_hash: String,
    package_hash: String,
    counter: usize,
    updater: usize,
    boot: usize,
}
impl Authorization {
    pub fn prepare(a: &Value, observation: &Capture) -> Result<Self, String> {
        let d = observation.fresh()?;
        if !d.idle() || d.serial != text(a, "serial")? || d.mac != text(a, "mac")? {
            return Err("The selected Time Stick changed or is busy.".into());
        }
        Self::parse(
            &decode(text(a, "containerBase64")?, 100752)?,
            d.clone(),
            *uuid(text(a, "transfer")?)?.as_bytes(),
            env!("CARGO_PKG_VERSION"),
        )
    }
    fn parse(
        container: &[u8],
        device: Device,
        owner: [u8; 16],
        app_version: &str,
    ) -> Result<Self, String> {
        if container.len() < 16 || container.len() > 100752 {
            return Err("Invalid firmware size.".into());
        }
        let ml = uint(container, 8, 4);
        if &container[..8] != b"TSTKFW01"
            || !(1..=2048).contains(&ml)
            || uint(container, 12, 2) != 384
            || uint(container, 14, 2) != 0
            || container.len() != 16 + ml + 384 + 98304
        {
            return Err("Invalid firmware container.".into());
        }
        let manifest = &container[16..16 + ml];
        let sig = &container[16 + ml..16 + ml + 384];
        let m: Value = serde_json::from_slice(manifest).map_err(|_| "Invalid firmware manifest")?;
        let o = m.as_object().ok_or("Invalid firmware manifest")?;
        if o.len() != FIELDS.split_whitespace().count()
            || !FIELDS.split_whitespace().all(|k| o.contains_key(k))
        {
            return Err("Unsupported firmware manifest fields.".into());
        }
        // Sort explicitly, independent of serde_json's preserve_order feature.
        let sorted = o.iter().collect::<std::collections::BTreeMap<_, _>>();
        if serde_json::to_vec(&sorted).map_err(|e| e.to_string())? != manifest {
            return Err("Firmware manifest is not canonical.".into());
        }
        let number = |k: &str| -> Result<usize, String> {
            m[k].as_u64()
                .filter(|n| *n <= u32::MAX as u64)
                .map(|n| n as usize)
                .ok_or(format!("Invalid firmware {k}"))
        };
        if number("schemaVersion")? != 1 || number("payloadLength")? != 98304 {
            return Err("Unsupported firmware schema or payload size.".into());
        }
        for (k, v) in [
            ("model", "TimeStick3"),
            ("chip", "AX88279A"),
            ("hardwareRevision", "V3"),
            ("imageABI", "tstk-rv32-app-v2"),
            ("payloadKind", "inactive-slot-image"),
            ("recoveryProtocol", "tstk-ab-v1"),
        ] {
            if text(&m, k)? != v {
                return Err("Firmware hardware or ABI mismatch.".into());
            }
        }
        let image = text(&m, "imageVersion")?;
        if image.is_empty()
            || image.len() > 64
            || !image.as_bytes()[0].is_ascii_alphanumeric()
            || !image
                .bytes()
                .all(|b| b.is_ascii_alphanumeric() || b"._-".contains(&b))
            || !["beta", "stable"].contains(&text(&m, "channel")?)
        {
            return Err("Invalid firmware version or channel.".into());
        }
        uuid(text(&m, "packageId")?)?;
        text(&m, "releaseNotes")?;
        if version(app_version)? < version(text(&m, "minimumAppVersion")?)? {
            return Err("Update Time Card Studio before installing this firmware.".into());
        }
        if !verify_bytes(
            text(&m, "keyId")?,
            text(&m, "signatureAlgorithm")?,
            &[DOMAIN, manifest].concat(),
            sig,
        ) {
            return Err("Firmware signature verification failed.".into());
        }
        let payload = container[16 + ml + 384..].to_vec();
        let payload_hash = text(&m, "payloadSHA256")?.to_owned();
        if hash(&payload) != payload_hash {
            return Err("Firmware payload verification failed.".into());
        }
        let counter = number("releaseCounter")?;
        let updater = number("minimumUpdaterABI")?;
        let boot = number("minimumBootloaderABI")?;
        let d = &device.bytes;
        // A legacy-only signed slot cannot authenticate the Ethernet selector on restart.
        if device.recovery == ETHERNET_RECOVERY && !payload.get(0x14000..0x15000)
            .is_some_and(|data| data.windows(32).any(|pin| pin == &d[246..278])) {
            return Err("The signed image does not support this Ethernet startup firmware.".into());
        }
        if !device.idle()
            || !device.capacity(updater, boot, ml)
            || device.confirmed() < 16
            || !(counter > device.confirmed()
                || (counter == device.confirmed() && payload_hash == hex(&d[214..246])))
            || !match d[20] {
                0 => d[182..214] == d[214..246] && uint(d, 24, 4) == device.confirmed(),
                1 => hex(&d[182..214]) == payload_hash && uint(d, 24, 4) == counter,
                2 => d[182..214] == d[246..278],
                _ => false,
            }
        {
            return Err(
                "Firmware is incompatible with this stick's confirmed image or recovery state."
                    .into(),
            );
        }
        Ok(Self {
            token: uuid::Uuid::new_v4().to_string(),
            owner,
            device,
            manifest: ml,
            auth: container[16..16 + ml + 384].to_vec(),
            payload,
            payload_hash,
            package_hash: hash(container),
            counter,
            updater,
            boot,
        })
    }
    pub fn receipt(&self) -> Value {
        json!({"token":self.token,"serial":self.device.serial,"mac":self.device.mac,"packageSHA256":self.package_hash,"recoveryImageSHA256":self.device.recovery})
    }
    pub fn permits(&self, a: &Value, wire: &[u8], capture: &Capture) -> bool {
        a["token"].as_str() == Some(&self.token)
            && packet(wire, false).is_some_and(|p| {
                p[12..28] == self.owner && capture.fresh().is_ok_and(|d| self.permits_device(d, &p))
            })
    }
    fn permits_device(&self, device: &Device, p: &[u8]) -> bool {
        let d = &device.bytes;
        let old = &self.device.bytes;
        if !device.idle()
            || device.serial != self.device.serial
            || device.mac != self.device.mac
            || device.recovery != self.device.recovery
            || d[214..246] != old[214..246]
            || device.confirmed() != self.device.confirmed()
            || !device.capacity(self.updater, self.boot, self.manifest)
        {
            return false;
        }
        let body = &p[32..p.len() - 4];
        let caps = uint(d, 4, 4);
        // The exact, already-confirmed bridge can only request recovery,
        // hold it, or let the resident authenticate and resume that slot.
        if self.counter <= self.device.confirmed() {
            if self.package_hash != STARTUP_PACKAGE || self.counter != device.confirmed()
                || self.payload_hash != hex(&d[214..246]) || !body.is_empty()
                || !matches!(device.recovery.as_str(), RECOVERY | ETHERNET_RECOVERY) {
                return false;
            }
            return match p[4] {
                0x18 => device.recovery == RECOVERY && d[20] == 0 && caps & 32 != 0
                    && d[182..214] == d[214..246] && uint(d, 24, 4) == self.counter,
                0x19 | 0x1a => d[20] == 2 && caps & 4 != 0 && d[182..214] == d[246..278],
                _ => false,
            };
        }
        if p[4] == 0x18 {
            return body.is_empty()
                && d[20] == 0
                && caps & 32 != 0
                && d[182..214] == old[214..246]
                && uint(d, 24, 4) == self.device.confirmed();
        }
        if p[4] == 0x16 {
            return body.is_empty()
                && d[20] == 1
                && caps & 16 != 0
                && hex(&d[182..214]) == self.payload_hash
                && uint(d, 24, 4) == self.counter;
        }
        if d[20] != 2 || d[182..214] != d[246..278] {
            return false;
        }
        if p[4] == 0x19 {
            return body.is_empty();
        }
        if caps & 15 != 15 {
            return false;
        }
        match p[4] {
            0x10 => body.len() == 4 && uint(body, 0, 2) == self.manifest && uint(body, 2, 2) == 384,
            0x11 | 0x13 => {
                let (head, src) = if p[4] == 0x11 {
                    (2, &self.auth)
                } else {
                    (4, &self.payload)
                };
                if body.len() <= head {
                    return false;
                }
                let at = uint(body, 0, head);
                at % 256 == 0 && at < src.len() && body[head..] == src[at..src.len().min(at + 256)]
            }
            0x12 | 0x14 | 0x15 | 0x17 => body.is_empty(),
            _ => false,
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    const PACKAGE: &[u8] = include_bytes!(
        "../../../../mobile/modules/timestick-native/ios/FactoryFirmware/TimeStick-V3-75.tspkg"
    );
    fn unhex(s: &str) -> Vec<u8> {
        (0..s.len())
            .step_by(2)
            .map(|i| u8::from_str_radix(&s[i..i + 2], 16).unwrap())
            .collect()
    }
    fn info() -> Vec<u8> {
        let mut d = vec![0; 278];
        d[2] = 2;
        d[4] = 63;
        d[8] = 1;
        d[10] = 1;
        d[12..16].copy_from_slice(&98304u32.to_le_bytes());
        d[16..18].copy_from_slice(&256u16.to_le_bytes());
        d[18..20].copy_from_slice(&2048u16.to_le_bytes());
        d[22] = 1;
        d[23] = 1;
        d[24] = 22;
        d[28] = 22;
        d[32..38].copy_from_slice(&unhex("cc4792001234"));
        for (at, s) in [
            (38, "00001234"),
            (70, "TimeStick3"),
            (86, "AX88279A"),
            (102, "V3"),
            (118, "tstk-rv32-app-v2"),
        ] {
            d[at..at + s.len()].copy_from_slice(s.as_bytes());
        }
        let old = unhex("7f70c3b0f38cb3ae5f92dfe509ff48cae42f83689ef75174c13cb8084b3619a6");
        d[182..214].copy_from_slice(&old);
        d[214..246].copy_from_slice(&old);
        d[246..].copy_from_slice(&unhex(RECOVERY));
        d
    }
    fn raw(op: u8, body: &[u8], response: bool) -> Vec<u8> {
        let mut b = vec![0; 32];
        b[..4].copy_from_slice(b"TUP1");
        b[4] = op;
        b[5] = u8::from(response);
        b[6..8].copy_from_slice(&(body.len() as u16).to_le_bytes());
        b[8] = 1;
        b[12..28].fill(1);
        b.extend(body);
        b.extend(crc32fast::hash(&b).to_le_bytes());
        b
    }
    fn wire(b: &[u8]) -> Vec<u8> {
        let mut w = vec![240, 125, 84, 83, 75, 4, 48];
        for v in b {
            w.extend([v & 127, v >> 7]);
        }
        w.push(247);
        w
    }
    fn auth() -> Authorization {
        Authorization::parse(PACKAGE, Device::parse(&info()).unwrap(), [1; 16], "1.1.11").unwrap()
    }
    #[test]
    fn only_the_configured_debug_device_can_use_the_bench_resident() {
        let mut boot = info();
        let target = bench_recovery();
        let digest = "8439f9c9ab21bff9cca8a235802984509d48fe8580acedc7f17a2774a8caf9ac";
        boot[246..].copy_from_slice(&unhex(digest));
        if let Some(target) = target.filter(|target| {
            target.serial == "00001234" && target.mac == "cc:47:92:00:12:34" && target.digest == digest
        }) {
            let device = Device::parse(&boot).unwrap();
            let authorization = Authorization::parse(PACKAGE, device, [1; 16], "1.1.11").unwrap();
            assert_eq!(authorization.receipt()["recoveryImageSHA256"], target.digest);
            boot[20] = 2;
            boot[182..214].copy_from_slice(&unhex(digest));
            let recovery = Device::parse(&boot).unwrap();
            assert!(authorization.permits_device(&recovery, &raw(0x19, &[], false)));
            let mut legacy = boot.clone();
            legacy[182..214].copy_from_slice(&unhex(RECOVERY));
            legacy[246..].copy_from_slice(&unhex(RECOVERY));
            assert!(!authorization.permits_device(&Device::parse(&legacy).unwrap(), &raw(0x19, &[], false)));
        } else {
            assert!(Device::parse(&boot).is_err());
        }
        for at in [37, 45, 246] {
            let mut other = boot.clone();
            other[at] ^= 1;
            assert!(Device::parse(&other).is_err());
        }
    }
    #[test]
    fn authenticated_release_rejects_corruption_and_old_apps() {
        let a = auth();
        assert_eq!(a.counter, 23);
        assert_eq!(a.payload.len(), 98304);
        assert_eq!(
            a.package_hash,
            "671c2ec566ac42b96cd38c6e435360d539996a8c75fd9ccb0907946810e7e758"
        );
        for at in [0, 8, 14, 20, 16 + a.manifest, PACKAGE.len() - 1] {
            let mut b = PACKAGE.to_vec();
            b[at] ^= 1;
            assert!(
                Authorization::parse(&b, Device::parse(&info()).unwrap(), [1; 16], "1.1.11")
                    .is_err(),
                "at {at}"
            );
        }
        assert!(
            Authorization::parse(PACKAGE, Device::parse(&info()).unwrap(), [1; 16], "1.1.10")
                .is_err()
        );
        let request = json!({"keyId":KEY,"algorithm":ALGORITHM,"messageBase64":STANDARD.encode([DOMAIN,&a.auth[..a.manifest]].concat()),"signatureBase64":STANDARD.encode(&a.auth[a.manifest..])});
        assert!(verify(&request));
        let mut bad = request;
        bad["keyId"] = json!("other");
        assert!(!verify(&bad));
    }
    #[test]
    fn authorization_binds_identity_baseline_capacity_and_exact_bytes() {
        let a = auth();
        let allow = |d: &[u8], op, body: &[u8]| {
            Device::parse(d).is_ok_and(|d| a.permits_device(&d, &raw(op, body, false)))
        };
        let mut d = info();
        assert!(allow(&d, 0x18, &[]));
        assert!(!allow(&d, 0x19, &[]));
        for at in [
            2, 4, 8, 10, 12, 16, 18, 20, 22, 23, 24, 28, 32, 38, 70, 86, 102, 118, 182, 214, 246,
        ] {
            let mut b = d.clone();
            b[at] = 0;
            if b == d {
                b[at] = 255;
            }
            assert!(!allow(&b, 0x18, &[]), "field {at}");
        }
        d[20] = 2;
        d[182..214].copy_from_slice(&unhex(RECOVERY));
        assert!(allow(&d, 0x19, &[]));
        assert!(allow(
            &d,
            0x10,
            &[(a.manifest & 255) as u8, (a.manifest >> 8) as u8, 128, 1]
        ));
        for (op, head, src) in [(0x11, 2, &a.auth), (0x13, 4, &a.payload)] {
            for at in (0..src.len()).step_by(256) {
                let mut b = (at as u32).to_le_bytes()[..head].to_vec();
                b.extend(&src[at..src.len().min(at + 256)]);
                assert!(allow(&d, op, &b));
                let last = b.len() - 1;
                b[last] ^= 1;
                assert!(!allow(&d, op, &b));
            }
        }
        assert!(!allow(&d, 0x16, &[]));
        d[20] = 1;
        d[24] = 23;
        d[182..214].copy_from_slice(&unhex(&a.payload_hash));
        assert!(allow(&d, 0x16, &[]));
        assert!(!allow(&d, 0x15, &[]));
        d[28] = 23;
        assert!(!allow(&d, 0x16, &[]));
    }
    #[test]
    fn query_must_be_correlated_fresh_and_consumed_before_each_write() {
        let a = auth();
        let args = json!({"token":a.token});
        let enter = wire(&raw(0x18, &[], false));
        let query = wire(&raw(1, &[], false));
        let reply = wire(&raw(1, &info(), true));
        let mut c = Capture::default();
        c.feed(&reply);
        assert!(!a.permits(&args, &enter, &c));
        c.sent(&query);
        let mut wrong = raw(1, &info(), true);
        wrong[8] = 2;
        let n = wrong.len() - 4;
        let crc = crc32fast::hash(&wrong[..n]);
        wrong[n..].copy_from_slice(&crc.to_le_bytes());
        c.feed(&wire(&wrong));
        assert!(!a.permits(&args, &enter, &c));
        for chunk in reply.chunks(17) {
            c.feed(chunk);
        }
        assert!(a.permits(&args, &enter, &c));
        assert!(!a.permits(&json!({"token":"wrong"}), &enter, &c));
        let mut other = raw(0x18, &[], false);
        other[12] = 2;
        let n = other.len() - 4;
        let crc = crc32fast::hash(&other[..n]);
        other[n..].copy_from_slice(&crc.to_le_bytes());
        assert!(!a.permits(&args, &wire(&other), &c));
        c.info.as_mut().unwrap().1 = Instant::now() - Duration::from_secs(3);
        assert!(!a.permits(&args, &enter, &c));
        c.sent(&query);
        c.feed(&reply);
        c.sent(&enter);
        assert!(!a.permits(&args, &enter, &c));
        c.sent(&query);
        c.sent(&[240, 125, 84, 83, 75, 3, 32, 247]);
        c.feed(&reply);
        assert!(!a.permits(&args, &enter, &c));
    }
    #[test]
    fn native_prepare_refuses_forged_identity_and_zero_transfer() {
        let mut c = Capture::default();
        c.sent(&wire(&raw(1, &[], false)));
        c.feed(&wire(&raw(1, &info(), true)));
        let mut a = json!({"serial":"00001234","mac":"cc:47:92:00:12:34","transfer":"11111111-2222-4333-8444-555555555555","containerBase64":STANDARD.encode(PACKAGE)});
        assert!(Authorization::prepare(&a, &c).is_ok());
        a["serial"] = json!("00009999");
        assert!(Authorization::prepare(&a, &c).is_err());
        a["serial"] = json!("00001234");
        a["transfer"] = json!("00000000-0000-0000-0000-000000000000");
        assert!(Authorization::prepare(&a, &c).is_err());
    }

    #[test]
    #[ignore = "requires the private 80.4 timing release"]
    fn ethernet_startup_receipts_are_bound_to_the_confirmed_bridge() {
        let container = std::fs::read(std::env::var("ISPCS_ETHERNET_FIRMWARE_PACKAGE").unwrap()).unwrap();
        let mut d = info();
        d[24] = 68;
        d[28] = 68;
        let prepare = |b: &[u8]| Authorization::parse(&container, Device::parse(b)?, [1;16], "1.1.17");
        assert!(prepare(&d).unwrap().permits_device(&Device::parse(&d).unwrap(), &raw(0x18,&[],false)));
        d[246..].copy_from_slice(&unhex(ETHERNET_RECOVERY));
        assert!(prepare(&d).is_err());
        d[24] = 72;
        d[28] = 72;
        d[182..214].copy_from_slice(&unhex(ETHERNET_TIMING));
        d[214..246].copy_from_slice(&unhex(ETHERNET_TIMING));
        for recovery in [RECOVERY, ETHERNET_RECOVERY] {
            d[246..].copy_from_slice(&unhex(recovery));
            let a = prepare(&d).unwrap();
            let allow = |b: &[u8], op| Device::parse(b).is_ok_and(|v| a.permits_device(&v, &raw(op,&[],false)));
            assert_eq!(allow(&d,0x18), recovery==RECOVERY);
            let mut rescue = d.clone();
            rescue[20] = 2;
            rescue[4] = 15;
            rescue[182..214].copy_from_slice(&unhex(recovery));
            assert!(allow(&rescue,0x19) && allow(&rescue,0x1a));
            assert!((0x10..=0x18).all(|op| !allow(&rescue,op)));
            assert!(!a.permits_device(&Device::parse(&rescue).unwrap(), &raw(0x1a,&[0],false)));
            for at in [22,23,37,182,214,246] {
                let mut wrong = rescue.clone();
                wrong[at] ^= 1;
                assert!(!allow(&wrong,0x1a));
            }
        }
    }
}
