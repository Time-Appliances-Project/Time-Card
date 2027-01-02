//! The pinned firmware 75 upgrade has its own native gate. Generic writes stay read-only.
use base64::{engine::general_purpose::STANDARD, Engine};
use ring::signature::{UnparsedPublicKey, RSA_PSS_2048_8192_SHA256};
use serde_json::{json, Value};
use sha2::{Digest, Sha256};
use std::{
    sync::OnceLock,
    time::{Duration, Instant},
};

const PACKAGE: &[u8] = include_bytes!(
    "../../../../mobile/modules/timestick-native/ios/FactoryFirmware/TimeStick-V3-75.tspkg"
);
const PUBLIC: &[u8] = include_bytes!(
    "../../../../mobile/modules/timestick-native/ios/FactoryFirmware/persistent-public.der"
);
const DOMAIN: &[u8] = b"TimeStick firmware package v1\n";
const RECOVERY: &str = "11eeb3dd2f65485ae1f6310938b7485b1a5c0ab5c1d2ca99c91e92ba935949d7";
const CURRENT: &str = "a59f3cebbaba26d8f437d9a610f5596228c8596aa89c3d5323a076159a54e5ff";
fn hash(b: &[u8]) -> String {
    format!("{:x}", Sha256::digest(b))
}
fn uint(b: &[u8], at: usize, n: usize) -> usize {
    b[at..at + n]
        .iter()
        .enumerate()
        .fold(0, |v, (i, x)| v | (usize::from(*x) << (8 * i)))
}
struct Assets {
    manifest: usize,
    auth: &'static [u8],
    payload: &'static [u8],
}
fn assets() -> Result<&'static Assets, String> {
    static ASSETS: OnceLock<Result<Assets, String>> = OnceLock::new();
    ASSETS
        .get_or_init(|| {
            if hash(PACKAGE) != "671c2ec566ac42b96cd38c6e435360d539996a8c75fd9ccb0907946810e7e758"
                || hash(PUBLIC)
                    != "d78d4d386280e26081c21780bf06f796cd2e82c56a0024d6bfe006646dcd4aa5"
            {
                return Err("The included firmware failed its pinned hash check.".into());
            }
            let ml = uint(PACKAGE, 8, 4);
            if &PACKAGE[..8] != b"TSTKFW01"
                || !(1..=2048).contains(&ml)
                || uint(PACKAGE, 12, 2) != 384
                || uint(PACKAGE, 14, 2) != 0
                || PACKAGE.len() != 16 + ml + 384 + 0x18000
            {
                return Err("Invalid included firmware container.".into());
            }
            let message = [DOMAIN, &PACKAGE[16..16 + ml]].concat();
            // The hash-pinned key is SPKI, whose 398-byte PKCS#1 public key follows its 24-byte wrapper.
            if PUBLIC.len() != 422
                || UnparsedPublicKey::new(&RSA_PSS_2048_8192_SHA256, &PUBLIC[24..])
                    .verify(&message, &PACKAGE[16 + ml..16 + ml + 384])
                    .is_err()
            {
                return Err("The included firmware signature is invalid.".into());
            }
            let payload = &PACKAGE[16 + ml + 384..];
            if hash(payload) != CURRENT {
                return Err("The included firmware image is invalid.".into());
            }
            Ok(Assets {
                manifest: ml,
                auth: &PACKAGE[16..16 + ml + 384],
                payload,
            })
        })
        .as_ref()
        .map_err(Clone::clone)
}
pub fn package() -> Result<Value, String> {
    assets()?;
    Ok(json!(STANDARD.encode(PACKAGE)))
}
pub fn verify(a: &Value) -> Result<Value, String> {
    let b = assets()?;
    let message = [DOMAIN, &b.auth[..b.manifest]].concat();
    Ok(json!(
        a["message"].as_str() == Some(STANDARD.encode(message).as_str())
            && a["signature"].as_str() == Some(STANDARD.encode(&b.auth[b.manifest..]).as_str())
    ))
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
    info: Option<(Vec<u8>, Instant)>,
}
impl Capture {
    pub fn sent(&mut self, wire: &[u8]) {
        if let Some(raw) = packet(wire, false) {
            if matches!(raw[4], 0x15 | 0x16 | 0x18) {
                self.info = None;
            }
            if raw[4] == 1 {
                self.query = Some(raw);
                self.info = None;
            }
        } else {
            // Any timing, I/O or clock command can invalidate an earlier idle
            // observation, including one whose query reply has not arrived yet.
            self.info = None;
            self.query = None;
        }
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
                        if raw[4] == 1 && raw[8..28] == q[8..28] && raw.len() == 314 {
                            self.info = Some((raw[32..310].to_vec(), Instant::now()));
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
    pub fn permits(&self, wire: &[u8], serial: &str, mac: &str) -> Result<bool, String> {
        let bundle = assets()?;
        let Some(p) = packet(wire, false) else {
            return Ok(false);
        };
        let Some((info, when)) = &self.info else {
            return Ok(false);
        };
        if when.elapsed() > Duration::from_secs(5) {
            return Ok(false);
        }
        Ok(permits(info, &p, serial, mac, bundle))
    }
}
fn permits(d: &[u8], p: &[u8], serial: &str, mac: &str, bundle: &Assets) -> bool {
    if d.len() != 278 || p.len() < 36 {
        return false;
    }
    let token = |at: usize, n: usize| {
        let bytes = &d[at..at + n];
        let end = bytes.iter().position(|b| *b == 0).unwrap_or(n);
        if bytes[end..].iter().any(|b| *b != 0) {
            return "";
        }
        std::str::from_utf8(&bytes[..end]).unwrap_or("")
    };
    let device_mac = d[32..38]
        .iter()
        .map(|b| format!("{b:02x}"))
        .collect::<Vec<_>>()
        .join(":");
    let caps = uint(d, 4, 4);
    let counter = uint(d, 28, 4);
    let digest = |at: usize| {
        d[at..at + 32]
            .iter()
            .map(|b| format!("{b:02x}"))
            .collect::<String>()
    };
    if uint(d, 0, 2) != 0
        || uint(d, 2, 2) != 2
        || caps & !63 != 0
        || d[22..24] != [1, 1]
        || token(38, 32) != serial
        || device_mac != mac
        || d[32] & 1 != 0
        || d[32..38] == [0; 6]
        || token(70, 16) != "TimeStick3"
        || token(86, 16) != "AX88279A"
        || token(102, 16) != "V3"
        || token(118, 32) != "tstk-rv32-app-v2"
        || digest(246) != RECOVERY
        || !((counter == 16
            && digest(214) == "e5605d4b8b1b27c37538114d0832eb28645f9325554694cfb2bb13d2d7eb3deb")
            || (counter == 21
                && digest(214)
                    == "79575c47718f6bb04799a34f52c650c274f1cd083811b5f6c75602706edc35e2")
            || (counter == 22 && digest(214) == "7f70c3b0f38cb3ae5f92dfe509ff48cae42f83689ef75174c13cb8084b3619a6"))
    {
        return false;
    }
    let body = &p[32..p.len() - 4];
    if p[4] == 0x18 {
        return body.is_empty()
            && d[20] == 0
            && caps & 32 != 0
            && digest(182) == digest(214)
            && uint(d, 24, 4) == counter;
    }
    if p[4] == 0x16 {
        return body.is_empty()
            && d[20] == 1
            && caps & 16 != 0
            && digest(182) == CURRENT
            && uint(d, 24, 4) == 23;
    }
    if d[20] != 2 || digest(182) != RECOVERY || caps & 15 != 15 {
        return false;
    }
    match p[4] {
        0x10 => body.len() == 4 && uint(body, 0, 2) == bundle.manifest && uint(body, 2, 2) == 384,
        0x11 | 0x13 => {
            let (header, source) = if p[4] == 0x11 {
                (2, bundle.auth)
            } else {
                (4, bundle.payload)
            };
            if body.len() <= header {
                return false;
            }
            let offset = uint(body, 0, header);
            offset % 256 == 0
                && offset < source.len()
                && body[header..] == source[offset..source.len().min(offset + 256)]
        }
        // Hold only the already identified, idle resident recovery while the
        // pinned installation transaction is reconstructed after reconnect.
        0x19 => body.is_empty(),
        0x12 | 0x14 | 0x15 | 0x17 => body.is_empty(),
        _ => false,
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    fn hex(s: &str) -> Vec<u8> {
        (0..s.len())
            .step_by(2)
            .map(|i| u8::from_str_radix(&s[i..i + 2], 16).unwrap())
            .collect()
    }
    fn info() -> Vec<u8> {
        let mut d = vec![0; 278];
        d[2] = 2;
        d[4] = 63;
        d[22] = 1;
        d[23] = 1;
        d[24] = 21;
        d[28] = 21;
        d[32..38].copy_from_slice(&hex("cc4792001234"));
        for (at, value) in [
            (38, "00001234"),
            (70, "TimeStick3"),
            (86, "AX88279A"),
            (102, "V3"),
            (118, "tstk-rv32-app-v2"),
        ] {
            d[at..at + value.len()].copy_from_slice(value.as_bytes());
        }
        let old = hex("79575c47718f6bb04799a34f52c650c274f1cd083811b5f6c75602706edc35e2");
        d[182..214].copy_from_slice(&old);
        d[214..246].copy_from_slice(&old);
        d[246..].copy_from_slice(&hex(RECOVERY));
        d
    }
    fn raw(op: u8, body: &[u8], response: bool) -> Vec<u8> {
        let mut b = vec![0; 32];
        b[..4].copy_from_slice(b"TUP1");
        b[4] = op;
        b[5] = u8::from(response);
        b[6..8].copy_from_slice(&(body.len() as u16).to_le_bytes());
        b[8] = 1;
        b[12] = 1;
        b.extend(body);
        b.extend(crc32fast::hash(&b).to_le_bytes());
        b
    }
    fn wire(raw: &[u8]) -> Vec<u8> {
        let mut w = vec![240, 125, 84, 83, 75, 4, 48];
        for x in raw {
            w.extend([x & 127, x >> 7]);
        }
        w.push(247);
        w
    }
    #[test]
    fn pinned_container_requires_exact_signed_bytes() {
        let a = assets().unwrap();
        assert_eq!(a.payload.len(), 0x18000);
        let mut request = json!({"message":STANDARD.encode([DOMAIN,&a.auth[..a.manifest]].concat()),"signature":STANDARD.encode(&a.auth[a.manifest..])});
        assert_eq!(verify(&request).unwrap(), json!(true));
        request["message"] = json!(STANDARD.encode(b"TimeStick RAM firmware package v1\n"));
        assert_eq!(verify(&request).unwrap(), json!(false));
    }
    #[test]
    fn pinned_updates_reject_other_units_images_states_and_modified_chunks() {
        let a = assets().unwrap();
        let mut d = info();
        let allow = |d: &[u8], op, body: &[u8]| {
            permits(d, &raw(op, body, false), "00001234", "cc:47:92:00:12:34", a)
        };
        assert!(allow(&d, 0x18, &[]));
        assert!(!allow(&d, 0x19, &[]));
        for at in [
            2, 4, 20, 22, 23, 24, 28, 32, 38, 70, 86, 102, 118, 182, 214, 246,
        ] {
            let mut changed = d.clone();
            changed[at] ^= 0x80;
            assert!(!allow(&changed, 0x18, &[]), "field {at}");
        }
        assert!(!permits(
            &d,
            &raw(0x18, &[], false),
            "00009999",
            "cc:47:92:00:12:34",
            a
        ));
        assert!(!allow(&d, 0x13, &[0; 260]));
        d[20] = 2;
        d[182..214].copy_from_slice(&hex(RECOVERY));
        assert!(allow(&d, 0x19, &[]));
        assert!(!allow(&d, 0x19, &[0]));
        let mut body = vec![0; 4];
        body.extend(&a.payload[..256]);
        assert!(allow(&d, 0x13, &body));
        body[17] ^= 1;
        assert!(!allow(&d, 0x13, &body));
        assert!(!allow(&d, 0x16, &[]));
        d[20] = 1;
        d[24] = 23;
        d[182..214].copy_from_slice(&hex(CURRENT));
        assert!(allow(&d, 0x16, &[]));
        assert!(!allow(&d, 0x13, &[0; 260]));
    }
    #[test]
    fn query_capture_requires_matching_fresh_reply_and_clears_on_reboot() {
        let q = wire(&raw(1, &[], false));
        let reply = wire(&raw(1, &info(), true));
        let mut c = Capture::default();
        c.feed(&reply);
        assert!(c.info.is_none());
        c.sent(&q);
        let mut wrong = raw(1, &info(), true);
        wrong[8] = 2;
        let n = wrong.len() - 4;
        let crc = crc32fast::hash(&wrong[..n]);
        wrong[n..].copy_from_slice(&crc.to_le_bytes());
        c.feed(&wire(&wrong));
        assert!(c.info.is_none());
        for piece in reply.chunks(17) {
            c.feed(piece);
        }
        let enter = wire(&raw(0x18, &[], false));
        assert!(c.permits(&enter, "00001234", "cc:47:92:00:12:34").unwrap());
        c.info.as_mut().unwrap().1 = Instant::now() - Duration::from_secs(6);
        assert!(!c.permits(&enter, "00001234", "cc:47:92:00:12:34").unwrap());
        c.sent(&q);
        assert!(c.info.is_none());
        c.feed(&reply);
        c.sent(&enter);
        assert!(c.info.is_none());
        c.sent(&q);
        c.sent(&[0xf0, 0x7d, 0x54, 0x53, 0x4b, 3, 32, 0xf7]);
        c.feed(&reply);
        assert!(c.info.is_none());
    }
}
