// Only caller-owned, Core-listed slots are usable. Never accept a URL or a local path.
use super::{read, uuid, Service, UNAVAILABLE};
use base64::{engine::general_purpose::STANDARD, Engine};
use serde_json::{json, Value};
use std::time::Duration;

const LIMIT: usize = 32 * 1024 * 1024;

fn mime(ext: &str) -> Option<&'static str> {
    Some(match ext {
        "png" => "image/png",
        "jpg" => "image/jpeg",
        "webp" => "image/webp",
        "bmp" => "image/bmp",
        "wav" => "audio/wav",
        "aiff" => "audio/aiff",
        "mp3" => "audio/mpeg",
        "flac" => "audio/flac",
        "ogg" => "audio/ogg",
        "m4a" => "audio/mp4",
        "mp4" => "video/mp4",
        "webm" => "video/webm",
        "mov" => "video/quicktime",
        "mkv" => "video/x-matroska",
        "vtt" => "text/vtt",
        "srt" => "application/x-subrip",
        _ => return None,
    })
}

fn scoped<'a>(path: &'a str, prefix: &str) -> Option<&'a str> {
    let (id, ext) = path.strip_prefix(prefix)?.split_once('.')?;
    if !uuid(id) || mime(ext).is_none() {
        return None;
    }
    Some(ext)
}

pub(super) async fn transfer(
    service: &Service,
    token: &str,
    workspace: &str,
    actor: &str,
    mut payload: Value,
) -> Result<Value, String> {
    let prefix = format!("{workspace}/{actor}/");
    let action = payload["action"].as_str().ok_or(UNAVAILABLE)?.to_owned();
    let fields = payload.as_object().ok_or(UNAVAILABLE)?.len();
    if payload["consent"] != true {
        return Err(UNAVAILABLE.into());
    }
    let mut bytes = None;
    let command = match action.as_str() {
        "upload" if fields == 5 => {
            let encoded = payload["data"].take();
            let encoded = encoded.as_str().ok_or(UNAVAILABLE)?;
            if encoded.len() > LIMIT.div_ceil(3) * 4 {
                return Err(UNAVAILABLE.into());
            }
            let data = STANDARD.decode(encoded).map_err(|_| UNAVAILABLE)?;
            if !(1..=LIMIT).contains(&data.len()) {
                return Err(UNAVAILABLE.into());
            }
            bytes = Some(data);
            let title = payload["title"].as_str().ok_or(UNAVAILABLE)?;
            if title.trim().is_empty()
                || title.chars().count() > 120
                || title.chars().any(char::is_control)
            {
                return Err(UNAVAILABLE.into());
            }
            let kind =
                mime(payload["extension"].as_str().ok_or(UNAVAILABLE)?).ok_or(UNAVAILABLE)?;
            json!({"operation":"media_reserve","workspace_id":workspace,"title":title,"mime":kind})
        }
        "download" | "delete" if fields == 3 => {
            scoped(payload["path"].as_str().ok_or(UNAVAILABLE)?, &prefix).ok_or(UNAVAILABLE)?;
            json!({"operation":"media_list","workspace_id":workspace})
        }
        _ => return Err(UNAVAILABLE.into()),
    };
    let result = read(
        service
            .http
            .post(format!("{}/v1/workflows", service.api))
            .bearer_auth(token)
            .json(&command),
        65536,
    )
    .await?;
    let rows = result.as_array().ok_or(UNAVAILABLE)?;
    let mut paths = std::collections::HashSet::new();
    if rows.len() > 20
        || rows.iter().any(|r| {
            r["workspace_id"] != workspace
                || r["actor_id"] != actor
                || !r["path"]
                    .as_str()
                    .is_some_and(|p| scoped(p, &prefix).is_some() && paths.insert(p))
        })
    {
        return Err(UNAVAILABLE.into());
    }
    let path = if bytes.is_some() {
        if rows.len() != 1 {
            return Err(UNAVAILABLE.into());
        }
        rows[0]["path"].as_str().ok_or(UNAVAILABLE)?
    } else {
        payload["path"].as_str().ok_or(UNAVAILABLE)?
    };
    if !paths.contains(path) {
        return Err(UNAVAILABLE.into());
    }
    let ext = scoped(path, &prefix).ok_or(UNAVAILABLE)?;
    let kind = mime(ext).ok_or(UNAVAILABLE)?;
    let base = format!("{}/storage/v1/object", service.auth);
    let object = format!("thinkframe-media/{path}");
    let auth = |req: reqwest::RequestBuilder| {
        req.bearer_auth(token)
            .header("apikey", &service.public_key)
            .header("Accept-Encoding", "identity")
            .timeout(Duration::from_secs(55))
    };
    if let Some(data) = bytes {
        if payload["extension"] != ext {
            return Err(UNAVAILABLE.into());
        }
        let reply = read(
            auth(service.http.post(format!("{base}/{object}")))
                .header("Content-Type", kind)
                .header("x-upsert", "false")
                .header("Cache-Control", "max-age=0")
                .body(data),
            8192,
        )
        .await?;
        if reply["Key"] != object {
            return Err(UNAVAILABLE.into());
        }
    } else if action == "delete" {
        let reply = read(
            auth(service.http.delete(format!("{base}/thinkframe-media")))
                .json(&json!({"prefixes":[path]})),
            65536,
        )
        .await?;
        if !reply
            .as_array()
            .is_some_and(|a| a.len() == 1 && a[0]["name"] == path)
        {
            return Err(UNAVAILABLE.into());
        }
    } else {
        let mut response = auth(service.http.get(format!("{base}/authenticated/{object}")))
            .send()
            .await
            .map_err(|_| UNAVAILABLE)?;
        if response.status() != 200
            || response.headers().contains_key("content-range")
            || response
                .headers()
                .get("content-type")
                .and_then(|v| v.to_str().ok())
                .and_then(|v| v.split(';').next())
                != Some(kind)
            || response.content_length().is_some_and(|n| n > LIMIT as u64)
            || response
                .headers()
                .get("content-encoding")
                .is_some_and(|v| v != "identity")
        {
            return Err(UNAVAILABLE.into());
        }
        let mut data = Vec::new();
        while let Some(chunk) = response.chunk().await.map_err(|_| UNAVAILABLE)? {
            if data.len() + chunk.len() > LIMIT {
                return Err(UNAVAILABLE.into());
            }
            data.extend_from_slice(&chunk);
        }
        if data.is_empty() {
            return Err(UNAVAILABLE.into());
        }
        return Ok(json!({"path":path,"data":STANDARD.encode(data)}));
    }
    Ok(json!({"path":path}))
}
