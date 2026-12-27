use serde_json::{Value, json};
use sha2::{Digest, Sha256};

const INVALID: &str = "INVALID_MEDIA_SAMPLE";

fn number<const N: usize>(bytes: &[u8], offset: usize) -> Result<[u8; N], &'static str> {
    bytes.get(offset..offset.checked_add(N).ok_or(INVALID)?)
        .ok_or(INVALID)?
        .try_into()
        .map_err(|_| INVALID)
}

fn png(bytes: &[u8]) -> Result<Value, &'static str> {
    if bytes.len() < 33 || number::<4>(bytes, 8)? != 13u32.to_be_bytes()
        || number::<4>(bytes, 12)? != *b"IHDR" {
        return Err(INVALID);
    }
    let width = u32::from_be_bytes(number(bytes, 16)?);
    let height = u32::from_be_bytes(number(bytes, 20)?);
    if !(1..=1_000_000).contains(&width) || !(1..=1_000_000).contains(&height) {
        return Err(INVALID);
    }
    Ok(json!({"format":"png","width":width,"height":height}))
}

fn wav(bytes: &[u8]) -> Result<Value, &'static str> {
    let declared = u32::from_le_bytes(number(bytes, 4)?) as usize;
    if number::<4>(bytes, 8)? != *b"WAVE" || declared.checked_add(8) != Some(bytes.len()) {
        return Err(INVALID);
    }
    let mut at = 12;
    let mut layout = None;
    let mut payload = None;
    while at < bytes.len() {
        let id = number::<4>(bytes, at)?;
        let size = u32::from_le_bytes(number(bytes, at + 4)?) as usize;
        let start = at + 8;
        let end = start.checked_add(size).ok_or(INVALID)?;
        let chunk = bytes.get(start..end).ok_or(INVALID)?;
        at = end.checked_add(size % 2).filter(|next| *next <= bytes.len()).ok_or(INVALID)?;
        match &id {
            b"fmt " if layout.is_none() => {
                if u16::from_le_bytes(number(chunk, 0)?) != 1 {
                    return Err(INVALID);
                }
                let channels = u16::from_le_bytes(number(chunk, 2)?);
                let rate = u32::from_le_bytes(number(chunk, 4)?);
                let block = u16::from_le_bytes(number(chunk, 12)?);
                let bits = u16::from_le_bytes(number(chunk, 14)?);
                let byte_rate = u32::from_le_bytes(number(chunk, 8)?);
                if !(1..=8).contains(&channels) || !(1..=384_000).contains(&rate)
                    || !matches!(bits, 8 | 16 | 24 | 32) || block != channels * (bits / 8)
                    || byte_rate != rate * u32::from(block) {
                    return Err(INVALID);
                }
                layout = Some((channels, rate, block, bits));
            }
            b"data" if payload.is_none() => payload = Some(chunk),
            b"fmt " | b"data" => return Err(INVALID),
            _ => {}
        }
    }
    let (channels, rate, block, bits) = layout.ok_or(INVALID)?;
    let payload = payload.ok_or(INVALID)?;
    if payload.len() % usize::from(block) != 0 {
        return Err(INVALID);
    }
    let frames = payload.len() / usize::from(block);
    // Normalize integer PCM into per-mille full scale. The input has already
    // been bounded to 4 KiB and aligned to complete interleaved frames.
    let mut peak = 0u64;
    let mut energy = 0u64;
    let width = usize::from(bits / 8);
    let scale = 1u64 << (bits - 1);
    for sample in payload.chunks_exact(width) {
        let signed = match width {
            1 => i32::from(sample[0]) - 128,
            2 => i32::from(i16::from_le_bytes(number(sample, 0)?)),
            3 => i32::from_le_bytes([0, sample[0], sample[1], sample[2]]) >> 8,
            4 => i32::from_le_bytes(number(sample, 0)?),
            _ => return Err(INVALID),
        };
        let level = u64::from(signed.unsigned_abs()) * 1000 / scale;
        peak = peak.max(level);
        energy += level * level;
    }
    let samples = payload.len() / width;
    let rms = ((energy as f64) / samples.max(1) as f64).sqrt() as u64;
    let duration_ms = (frames as u64 * 1000) / u64::from(rate);
    Ok(json!({
        "format":"pcm-wav","channels":channels,"sample_rate":rate,"bits_per_sample":bits,
        "frames":frames,"duration_ms":duration_ms,"peak_per_mille":peak,"rms_per_mille":rms
    }))
}

fn mp4(bytes: &[u8]) -> Result<Value, &'static str> {
    let size = u32::from_be_bytes(number(bytes, 0)?) as usize;
    let brand = number::<4>(bytes, 8)?;
    if size < 16 || size > bytes.len() || !size.is_multiple_of(4)
        || !matches!(&brand, b"isom" | b"iso2" | b"mp41" | b"mp42" | b"avc1" | b"M4V ") {
        return Err(INVALID);
    }
    Ok(json!({"format":"mp4-container","major_brand":std::str::from_utf8(&brand).map_err(|_| INVALID)?}))
}

pub fn inspect(input: &str) -> Result<Value, &'static str> {
    if !(16..=8192).contains(&input.len()) || !input.len().is_multiple_of(2) || !input.bytes().all(|byte| byte.is_ascii_hexdigit()) {
        return Err(INVALID);
    }
    let bytes: Vec<u8> = (0..input.len()).step_by(2)
        .map(|at| u8::from_str_radix(&input[at..at + 2], 16).map_err(|_| INVALID))
        .collect::<Result<_, _>>()?;
    // The probe reads only bounded headers and container lengths. It never
    // decompresses pixels or executes a media codec or external process.
    let metadata = if bytes.starts_with(b"\x89PNG\r\n\x1a\n") {
        png(&bytes)?
    } else if bytes.starts_with(b"RIFF") {
        wav(&bytes)?
    } else if bytes.get(4..8) == Some(b"ftyp".as_slice()) {
        mp4(&bytes)?
    } else {
        return Err(INVALID);
    };
    Ok(json!({
        "bytes": bytes.len(),
        "sha256": format!("{:x}", Sha256::digest(&bytes)),
        "metadata": metadata
    }))
}
