use base64::{engine::general_purpose::STANDARD, Engine};
use ring::signature::{RsaPublicKeyComponents, RSA_PSS_2048_8192_SHA256};
use serde_json::Value;

// RAM-only public authority. Persistent firmware updates have no keys here.
const KEY_ID: &str = "timestick-ram-2026-01";
const MODULUS: &str = "nCU4aPtPbbhWOf5Y7/JC058MVLxoWKJybbQH//5eJVirJ19M5v8P2r3a6ETDVxNHFFezZowGihHFgX3AmmiSHPiAF5rP7r1u8/HfWPYWyqxEvI5fli+CWl8gqU4O3VN8kO0ExwyCxSfLlq/D/ICe9FK/0RMEzGQh9CIEn1iZ1yvquHBxHGmlJnBCWMAHpIFqDz6846kGfnhnbL/CG/uonfo4gg4f/dNDAn8joyRifj0/OfjZ5Xk6ZEKBRKQKEFltASdG24c5xy4ddyOjjUZsue1qU4dZqyCkxnpmNMSl6SaMpvYt6Yan0onIV2MHvMO/O4QiUwnD25NnzCjrPiFHZde8ihuEHiLkMnMgvgwwBrm7qldCYkyQ9LoYHHbui7uvkTqFZde1YM+RqvlbEryjwN7+DOvFN8UEpcuLYoaoGm42NIzXxCGL7kaoJbZOW9kwwo/p+OOIDTWQDWUV5jvISXx92yrnbbq4aA1W7qMJwSfgzOfDjj+0aNE5od57k1Hr";
const DOMAIN: &[u8] = b"TimeStick RAM firmware package v1\n";
pub fn verify(a: &Value) -> bool {
    if a["keyId"].as_str() != Some(KEY_ID) || a["algorithm"].as_str() != Some("rsa-pss-sha256-3072")
    {
        return false;
    }
    let decoded = |field: &str, maximum: usize| -> Option<Vec<u8>> {
        let text = a[field].as_str()?;
        if text.len() > maximum.div_ceil(3) * 4 {
            return None;
        }
        let bytes = STANDARD.decode(text).ok()?;
        (bytes.len() <= maximum && STANDARD.encode(&bytes) == text).then_some(bytes)
    };
    let Some(message) = decoded("messageBase64", DOMAIN.len() + 2048) else {
        return false;
    };
    let Some(proof) = decoded("signatureBase64", 384) else {
        return false;
    };
    if message.len() <= DOMAIN.len() || !message.starts_with(DOMAIN) || proof.len() != 384 {
        return false;
    }
    let modulus = STANDARD.decode(MODULUS).expect("compiled public modulus");
    RsaPublicKeyComponents {
        n: modulus.as_slice(),
        e: &[1, 0, 1],
    }
    .verify(&RSA_PSS_2048_8192_SHA256, &message, &proof)
    .is_ok()
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn production_authority_is_ram_only_and_bounded() {
        let fixture: Value = serde_json::from_str(include_str!(
            "../../../../mobile/test/timestick/fixtures/ram-release-authority.json"
        ))
        .unwrap();
        assert!(verify(&fixture));
        for field in ["keyId", "algorithm", "messageBase64", "signatureBase64"] {
            let mut altered = fixture.clone();
            altered[field] = Value::String("invalid".into());
            assert!(!verify(&altered));
        }
        let mut altered = fixture.clone();
        altered["messageBase64"] =
            Value::String(STANDARD.encode(b"TimeStick firmware package v1\nwrong-purpose"));
        assert!(!verify(&altered));
        altered["messageBase64"] = Value::String("A".repeat(10000));
        assert!(!verify(&altered));
    }
}
