pub fn raw(wire: &[u8]) -> Result<Vec<u8>, String> {
    if wire.len() < 8
        || wire.len() > 848
        || wire.len() % 2 != 0
        || wire[..5] != [240, 125, 84, 83, 75]
        || wire.last() != Some(&247)
    {
        return Err("Invalid USB frame".into());
    }
    wire[7..wire.len() - 1]
        .chunks_exact(2)
        .map(|b| {
            if b[0] < 128 && b[1] < 2 {
                Ok(b[0] | b[1] << 7)
            } else {
                Err("Invalid MIDI encoding".into())
            }
        })
        .collect()
}
pub fn checked_payload(b: &[u8]) -> Option<&[u8]> {
    let (data, tail) = b.split_at(b.len().checked_sub(2)?);
    let mut crc = 0xffffu16;
    for byte in data {
        crc ^= u16::from(*byte) << 8;
        for _ in 0..8 {
            crc = (crc << 1) ^ if crc & 0x8000 != 0 { 0x1021 } else { 0 };
        }
    }
    (crc.to_le_bytes() == tail).then_some(data)
}

fn command_allowed(version: u8, data: &[u8], stop_only: bool) -> bool {
    if !matches!(data.len(), 22 | 30) {
        return false;
    }
    let word = |at: usize| u32::from_le_bytes(data[at..at + 4].try_into().unwrap());
    let op = data[8];
    let profile = data[9];
    let flags = data[11];
    let value = word(12);
    if word(0) == 0
        || !(1..u32::MAX).contains(&word(4))
        || data[16] & 1 != 0
        || data[16..22] == [0; 6]
        || (stop_only && op != 3)
    {
        return false;
    }
    if version != 3 {
        if data.len() != 22 || profile != 1 {
            return false;
        }
        if version == 6 && op == 7 {
            let count = usize::from(data[10]);
            return flags == 0
                && (1..=4).contains(&count)
                && data[12 + count..16].iter().all(|v| *v == 0);
        }
        if data[10] != 0 || flags != u8::from(version == 6 && op == 6) {
            return false;
        }
        return match (version, op) {
            (5 | 6, 1 | 3) | (6, 8 | 9) => value == 0,
            (5 | 6, 2) | (6, 6) => matches!(value, 9600 | 19200 | 38400 | 57600 | 115200),
            (5 | 6, 4) => value != 0,
            (6, 5) => value <= 15 && value & 3 != 3,
            _ => false,
        };
    }
    if data[10] != 42
        || !(1..=5).contains(&profile)
        || (profile == 5 && !matches!(op, 2..=4))
        || flags > 1
        || (profile == 4 && flags != 0)
        || (data.len() == 30) != matches!(op, 7 | 9 | 10)
    {
        return false;
    }
    match op {
        1 => value == 0,
        2 if flags == 1 => value == 15,
        2 => (5..=60).contains(&value),
        3 | 6 | 8 => flags == 0 && value == 0,
        4 => flags == 1 && value != 0,
        11 => flags == 0 && value <= 256,
        5 => flags == 0 && matches!(value, 0 | 1 | 2 | 4),
        7 => flags == 0 && profile == 3 && (value as i32).unsigned_abs() <= 100000 && word(22) != 0,
        9 | 10 => {
            flags == 0
                && profile == 4
                && word(26) != 0
                && if op == 9 {
                    (value as i32).unsigned_abs() <= 100000 && word(22) == 0
                } else {
                    (value as i32).unsigned_abs() <= 999999999
                }
        }
        _ => false,
    }
}
#[cfg(any(windows, target_os = "linux"))]
pub fn boot_timing(wire: &[u8]) -> bool {
    let Ok(b) = raw(wire) else { return false };
    b.len() == 42 && wire[5..7] == [4, 48] && b[..8] == [84, 85, 80, 49, 27, 0, 6, 0] &&
        b[8..12] != [0; 4] && b[12..28] != [0; 16] && b[28..32] == [0; 4] &&
        b[32] & 1 == 0 && b[32..38] != [0; 6] && crc32fast::hash(&b[..38]).to_le_bytes() == b[38..42]
}
pub fn allowed(wire: &[u8], stop_only: bool) -> bool {
    let Ok(b) = raw(wire) else { return false };
    if matches!(b.len(), 24 | 32) && matches!((wire[5], wire[6]), (3, 32) | (5 | 6, 64)) {
        return checked_payload(&b).is_some_and(|data| command_allowed(wire[5], data, stop_only));
    }
    if stop_only || b.len() < 36 {
        return false;
    }
    let ram = wire[5] == 5 && wire[6] == 64 && &b[..4] == b"TVR1";
    let flash = wire[5] == 4 && wire[6] == 48 && &b[..4] == b"TUP1";
    let auth = wire[5] == 6 && wire[6] == 65 && &b[..4] == b"TBA1";
    // Recovery qualification allowlist is empty. No persistent mutation is allowed.
    if !(ram || flash || auth)
        || (auth && (b[8..12] == [0; 4] || b[12..28] == [0; 16]))
        || !(if auth {
            [1, 2, 16, 17, 18, 19, 20, 21].contains(&b[4])
        } else if ram {
            (1..=7).contains(&b[4])
        } else {
            (1..=2).contains(&b[4])
        })
        || b[5] != 0
        || b[28..32] != [0; 4]
    {
        return false;
    }
    let size = u16::from_le_bytes([b[6], b[7]]) as usize;
    size <= if ram || auth { 160 } else { 384 }
        && b.len() == size + 36
        && crc32fast::hash(&b[..b.len() - 4])
            == u32::from_le_bytes(b[b.len() - 4..].try_into().unwrap())
}
#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn domain_zero_and_query_have_distinct_values_and_no_shutdown_permission() {
        let mut b = [0u8; 22]; b[0] = 1; b[4] = 2; b[8] = 11; b[9] = 1; b[10] = 42; b[16] = 2;
        for value in [0u32, 42, 255, 256] {
            b[12..16].copy_from_slice(&value.to_le_bytes());
            assert!(command_allowed(3, &b, false)); assert!(!command_allowed(3, &b, true));
        }
        b[12..16].copy_from_slice(&257u32.to_le_bytes()); assert!(!command_allowed(3, &b, false));
        b[12..16].fill(0); b[11] = 1; assert!(!command_allowed(3, &b, false));
    }
    fn packet(op: u8) -> Vec<u8> {
        let mut b = vec![0u8; 36];
        b[..4].copy_from_slice(b"TUP1");
        b[4] = op;
        b[8] = 1;
        let crc = crc32fast::hash(&b[..32]);
        b[32..].copy_from_slice(&crc.to_le_bytes());
        let mut w = vec![240, 125, 84, 83, 75, 4, 48];
        for x in b {
            w.extend([x & 127, x >> 7]);
        }
        w.push(247);
        w
    }
    #[test]
    fn mutation_denied_below_frontend() {
        assert!(allowed(&packet(1), false));
        assert!(allowed(&packet(2), false));
        for op in 16..=24 {
            assert!(!allowed(&packet(op), false));
        }
    }
    #[test]
    fn corrupt_and_stop_cache_rejected() {
        let mut p = packet(1);
        assert!(!allowed(&p, true));
        p[10] ^= 1;
        assert!(!allowed(&p, false));
        assert!(!allowed(&[0xf0; 900], false));
    }
    #[test]
    fn auth_is_bounded_and_never_a_persistent_write_or_shutdown_cache() {
        let make = |op: u8, size: usize, owner: bool, request: bool| {
            let mut b = vec![0; 36 + size];
            b[..4].copy_from_slice(b"TBA1");
            b[4] = op;
            b[6..8].copy_from_slice(&(size as u16).to_le_bytes());
            b[8] = u8::from(request);
            b[12] = u8::from(owner);
            let crc = crc32fast::hash(&b[..32 + size]);
            b[32 + size..].copy_from_slice(&crc.to_le_bytes());
            let mut w = vec![240, 125, 84, 83, 75, 6, 65];
            for x in b {
                w.extend([x & 127, x >> 7]);
            }
            w.push(247);
            w
        };
        for op in [1, 2, 16, 17, 18, 19, 20, 21] {
            assert!(allowed(&make(op, 160, true, true), false));
            assert!(!allowed(&make(op, 0, true, true), true));
        }
        for frame in [
            make(22, 0, true, true),
            make(1, 161, true, true),
            make(1, 0, false, true),
            make(1, 0, true, false),
        ] {
            assert!(!allowed(&frame, false));
        }
    }
}
