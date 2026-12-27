//! Pure, allowlisted tools over a bounded Unix-socket protocol.
//! Only startup manages the private socket. Tools have no filesystem or network access.
#![forbid(unsafe_code)]

mod media;
mod diff;
mod render;

use serde::{Deserialize, Serialize};
use serde_json::{Value, json};
use sha2::{Digest, Sha256};
use std::io::{self, Read, Write};
use std::fs::{self, File};
use std::os::unix::fs::{FileTypeExt, MetadataExt, OpenOptionsExt, PermissionsExt};
use std::os::unix::net::{UnixListener, UnixStream};
use std::path::Path;
use std::time::{Duration, Instant};

const SOCKET: &str = "/run/thinkframe/tools/tool.sock";
const MAX_FRAME: usize = 64 * 1024;
const MAX_INPUT: usize = 16 * 1024;
const EXCHANGE_BUDGET: Duration = Duration::from_secs(2);

// Resource limits for pure-tool execution
const MAX_CPU_SECS: u64 = 5;
const MAX_MEMORY_BYTES: u64 = 64 * 1024 * 1024;
const MAX_FSIZE: u64 = 1024 * 1024;
const MAX_FILES: u64 = 16;
const MAX_PROCESSES: u64 = 1;

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Request {
    invocation_id: String,
    name: String,
    input: String,
    #[serde(default)]
    input_digest: Option<String>,
}

#[derive(Serialize)]
struct Response {
    invocation_id: String,
    data: Option<Value>,
    error: Option<&'static str>,
}

fn canonical_uuid(value: &str) -> bool {
    value.len() == 36 && value.bytes().enumerate().all(|(i, b)| {
        if matches!(i, 8 | 13 | 18 | 23) { b == b'-' }
        else { b.is_ascii_digit() || (b'a'..=b'f').contains(&b) }
    })
}

fn set_resource_limits() -> io::Result<()> {
    use nix::sys::resource::{getrlimit, setrlimit, Resource};

    // Keep stricter container limits. The CPU ceiling applies to the lifetime
    // of this process, while EXCHANGE_BUDGET bounds each individual request.
    for (resource, ceiling) in [
        (Resource::RLIMIT_CPU, MAX_CPU_SECS),
        (Resource::RLIMIT_AS, MAX_MEMORY_BYTES),
        (Resource::RLIMIT_FSIZE, MAX_FSIZE),
        (Resource::RLIMIT_NOFILE, MAX_FILES),
        (Resource::RLIMIT_NPROC, MAX_PROCESSES),
    ] {
        let (soft, hard) = getrlimit(resource)?;
        let bound = ceiling.min(soft).min(hard);
        setrlimit(resource, bound, bound)?;
    }
    Ok(())
}

fn execute(req: &Request) -> Result<Value, &'static str> {
    if !canonical_uuid(&req.invocation_id) ||
        req.input.len() > MAX_INPUT {
        return Err("INVALID_INPUT");
    }
    if let Some(digest) = &req.input_digest
        && digest != &format!("{:x}", Sha256::digest(req.input.as_bytes()))
    {
        return Err("INVALID_INPUT");
    }
    match req.name.as_str() {
        "text_stats" => Ok(json!({
            "bytes": req.input.len(),
            "characters": req.input.chars().count(),
            "words": req.input.split_whitespace().count(),
            "lines": req.input.lines().count()
        })),
        "sha256" => Ok(json!({"sha256": format!("{:x}", Sha256::digest(req.input.as_bytes()))})),
        "line_diff" => diff::measure(&req.input),
        "media_info" => media::inspect(&req.input),
        "render_media" => render::render(&req.input),
        "json_keys" => {
            let value: Value = serde_json::from_str(&req.input).map_err(|_| "INVALID_JSON")?;
            let object = value.as_object().ok_or("JSON_OBJECT_REQUIRED")?;
            if object.len() > 128 || object.keys().any(|key| key.len() > 256) {
                return Err("JSON_KEYS_EXCEED_BOUND");
            }
            Ok(json!({"keys": object.keys().collect::<Vec<_>>()}))
        }
        _ => Err("TOOL_NOT_ALLOWED"),
    }
}

fn remaining(deadline: Instant) -> io::Result<Duration> {
    let available = deadline.checked_duration_since(Instant::now())
        .filter(|d| !d.is_zero())
        .ok_or_else(|| io::Error::new(io::ErrorKind::TimedOut, "Exchange deadline exceeded"))?;
    Ok(available)
}

// OS socket timeouts alone reset after each partial read. Use one monotonic
// budget across header, payload, pure-tool execution and response writes.
fn read_bounded(socket: &mut UnixStream, buffer: &mut [u8], deadline: Instant) -> io::Result<()> {
    let mut offset = 0;
    while offset < buffer.len() {
        socket.set_read_timeout(Some(remaining(deadline)?))?;
        match socket.read(&mut buffer[offset..]) {
            Ok(0) => return Err(io::Error::new(io::ErrorKind::UnexpectedEof, "Incomplete frame")),
            Ok(n) => offset += n,
            Err(e) if e.kind() == io::ErrorKind::Interrupted => continue,
            Err(e) => return Err(e),
        }
    }
    remaining(deadline)?;
    Ok(())
}

fn write_bounded(socket: &mut UnixStream, buffer: &[u8], deadline: Instant) -> io::Result<()> {
    let mut offset = 0;
    while offset < buffer.len() {
        socket.set_write_timeout(Some(remaining(deadline)?))?;
        match socket.write(&buffer[offset..]) {
            Ok(0) => return Err(io::Error::new(io::ErrorKind::WriteZero, "Incomplete response")),
            Ok(n) => offset += n,
            Err(e) if e.kind() == io::ErrorKind::Interrupted => continue,
            Err(e) => return Err(e),
        }
    }
    remaining(deadline)?;
    Ok(())
}

fn exchange(mut socket: UnixStream) -> io::Result<()> {
    let deadline = Instant::now() + EXCHANGE_BUDGET;
    let mut length = [0u8; 4];
    read_bounded(&mut socket, &mut length, deadline)?;
    let size = u32::from_be_bytes(length) as usize;
    if size == 0 || size > MAX_FRAME {
        return Err(io::Error::new(io::ErrorKind::InvalidData, "Invalid frame"));
    }
    let mut payload = vec![0u8; size];
    read_bounded(&mut socket, &mut payload, deadline)?;
    let request: Request = serde_json::from_slice(&payload)
        .map_err(|_| io::Error::new(io::ErrorKind::InvalidData, "Invalid request"))?;
    remaining(deadline)?;
    let outcome = execute(&request);
    remaining(deadline)?;
    let response = match outcome {
        Ok(data) => Response { invocation_id: request.invocation_id, data: Some(data), error: None },
        Err(error) => Response { invocation_id: request.invocation_id, data: None, error: Some(error) },
    };
    let body = serde_json::to_vec(&response)
        .map_err(|_| io::Error::other("Invalid response"))?;
    if body.len() > MAX_FRAME {
        return Err(io::Error::new(io::ErrorKind::InvalidData, "Response too large"));
    }
    write_bounded(&mut socket, &(body.len() as u32).to_be_bytes(), deadline)?;
    write_bounded(&mut socket, &body, deadline)?;
    Ok(())
}

// The directory is a dedicated bind mount, writable only by the sandbox.
// Lock its inode for the whole listener lifetime, including crash recovery.
fn bind_private(path: &Path) -> io::Result<(File, UnixListener)> {
    let dir = File::options().read(true)
        .custom_flags(libc::O_DIRECTORY | libc::O_NOFOLLOW)
        .open(path.parent().ok_or(io::ErrorKind::InvalidInput)?)?;
    let owner = nix::unistd::geteuid().as_raw();
    let meta = dir.metadata()?;
    if meta.uid() != owner || meta.mode() & 0o7777 != 0o700 {
        return Err(io::ErrorKind::PermissionDenied.into());
    }
    dir.try_lock()?;
    match fs::symlink_metadata(path) {
        Ok(entry) => {
            // Never replace a live listener, a symlink, or an unrelated file.
            if !entry.file_type().is_socket() || entry.uid() != owner
                || entry.mode() & 0o7777 != 0o600 || entry.nlink() != 1
                || !matches!(UnixStream::connect(path), Err(e) if e.kind() == io::ErrorKind::ConnectionRefused)
            {
                return Err(io::ErrorKind::AddrInUse.into());
            }
            fs::remove_file(path)?;
        }
        Err(e) if e.kind() == io::ErrorKind::NotFound => {}
        Err(e) => return Err(e),
    }
    let listener = UnixListener::bind(path)?;
    fs::set_permissions(path, fs::Permissions::from_mode(0o600))?;
    Ok((dir, listener))
}

fn main() -> io::Result<()> {
    set_resource_limits()?;
    // Process-wide, once at startup. No permissive window while binding.
    nix::sys::stat::umask(nix::sys::stat::Mode::from_bits_truncate(0o177));
    let (_lock, listener) = bind_private(Path::new(SOCKET))?;
    for connection in listener.incoming() {
        match connection {
            Ok(socket) => { let _ = exchange(socket); }
            Err(e) if matches!(e.kind(), io::ErrorKind::Interrupted | io::ErrorKind::ConnectionAborted) => continue,
            Err(e) => return Err(e),
        }
    }
    Ok(())
}

#[cfg(test)]
mod tests;
