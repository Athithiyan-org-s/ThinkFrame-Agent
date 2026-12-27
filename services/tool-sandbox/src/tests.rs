use super::*;
use std::net::Shutdown;
use std::os::unix::fs::{DirBuilderExt, PermissionsExt};

const ID: &str = "aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee";

fn send(body: &[u8], length: usize) -> io::Result<Value> {
    let (mut client, server) = UnixStream::pair()?;
    client.write_all(&(length as u32).to_be_bytes())?;
    client.write_all(body)?;
    client.shutdown(Shutdown::Write)?;
    exchange(server)?;
    let mut length = [0; 4];
    client.read_exact(&mut length)?;
    let size = u32::from_be_bytes(length) as usize;
    assert!((1..=MAX_FRAME).contains(&size));
    let mut data = vec![0; size];
    client.read_exact(&mut data)?;
    Ok(serde_json::from_slice(&data)?)
}

fn call(name: &str, input: &str) -> Value {
    let body = json!({"invocation_id":ID, "name":name, "input":input,
        "input_digest":format!("{:x}", Sha256::digest(input.as_bytes()))}).to_string();
    let reply = send(body.as_bytes(), body.len()).unwrap();
    assert_eq!(reply["invocation_id"], ID);
    reply
}

#[test]
fn framed_tools_bind_unicode_and_comparisons() {
    assert_eq!(call("text_stats", "a\r\nβ")["data"],
        json!({"bytes":5,"characters":4,"words":2,"lines":2}));
    assert_eq!(call("line_diff", "a\r\nb\r\n--- revised ---\r\nb\nc")["data"],
        json!({"unchanged":1,"added":1,"removed":1}));
    assert_eq!(call("json_keys", r#"{"z":1,"a":2}"#)["data"], json!({"keys":["a","z"]}));
}

#[test]
fn reject_incomplete_oversized_and_ambiguous_requests() {
    for (body, size) in [("", 0), ("", MAX_FRAME + 1), ("{", 2), ("{}", 2)] {
        assert!(send(body.as_bytes(), size).is_err());
    }
    let body = format!(r#"{{"invocation_id":"{ID}","name":"sha256","name":"text_stats","input":"a"}}"#);
    assert!(send(body.as_bytes(), body.len()).is_err());
    let body = json!({"invocation_id":ID,"name":"text_stats","input":"a","input_digest":"wrong"}).to_string();
    assert_eq!(send(body.as_bytes(), body.len()).unwrap()["error"], "INVALID_INPUT");
    assert_eq!(call("unknown", "a")["error"], "TOOL_NOT_ALLOWED");
    assert_eq!(call("text_stats", &"a".repeat(MAX_INPUT+1))["error"], "INVALID_INPUT");
    assert_eq!(call("text_stats", &"a".repeat(MAX_INPUT))["data"]["bytes"], MAX_INPUT);
}

#[test]
fn reject_wrong_socket_directory_and_preexisting_files() {
    let dir = std::env::temp_dir().join(format!("thinkframe-bind-{}", std::process::id()));
    fs::DirBuilder::new().mode(0o700).create(&dir).unwrap();
    let path = dir.join("tool.sock");
    fs::write(&path, b"keep").unwrap();
    assert_eq!(bind_private(&path).unwrap_err().kind(), io::ErrorKind::AddrInUse);
    assert_eq!(fs::read(&path).unwrap(), b"keep");
    fs::remove_file(&path).unwrap();
    std::os::unix::fs::symlink("absent", &path).unwrap();
    assert_eq!(bind_private(&path).unwrap_err().kind(), io::ErrorKind::AddrInUse);
    assert!(path.is_symlink());
    fs::remove_file(&path).unwrap();
    fs::set_permissions(&dir, fs::Permissions::from_mode(0o750)).unwrap();
    assert_eq!(bind_private(&path).unwrap_err().kind(), io::ErrorKind::PermissionDenied);
    fs::remove_dir(dir).unwrap();
}

#[test]
fn recover_refused_socket_only_after_exclusive_owner_exits() {
    let dir = std::env::temp_dir().join(format!("thinkframe-restart-{}", std::process::id()));
    fs::DirBuilder::new().mode(0o700).create(&dir).unwrap();
    let path = dir.join("tool.sock");
    let first = bind_private(&path).unwrap();
    assert_eq!(fs::symlink_metadata(&path).unwrap().mode() & 0o777, 0o600);
    assert!(bind_private(&path).is_err());
    drop(first.0);
    assert_eq!(bind_private(&path).unwrap_err().kind(), io::ErrorKind::AddrInUse);
    drop(first.1);
    let second = bind_private(&path).unwrap();
    UnixStream::connect(&path).unwrap();
    drop(second);
    fs::remove_file(path).unwrap();
    fs::remove_dir(dir).unwrap();
}
