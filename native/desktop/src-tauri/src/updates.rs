//! Explicit signed updates, isolated from the remote workspace and JS plugins.
//! The release endpoint and public verification key are build-time inputs.
use std::sync::{Mutex, atomic::{AtomicBool, AtomicU64, Ordering}};
use std::time::{Duration, Instant};
use serde::Serialize;
use tauri::{AppHandle, Manager, State, WebviewWindow};
use tauri_plugin_updater::{Update, UpdaterExt};
use url::Url;

const MAX_MANIFEST: usize = 64 * 1024;
const MAX_PACKAGE: usize = 256 * 1024 * 1024;
const PENDING_TTL: Duration = Duration::from_secs(600);

struct Pending {
    review: u64,
    update: Update,
    observed: Instant,
}

#[derive(Default)]
pub(crate) struct UpdateState {
    busy: AtomicBool,
    review: AtomicU64,
    pending: Mutex<Option<Pending>>,
    installed: AtomicBool,
}

pub(crate) struct Busy<'a>(&'a AtomicBool);
impl Drop for Busy<'_> {
    fn drop(&mut self) { self.0.store(false, Ordering::Release); }
}

pub(crate) fn admission(state: &UpdateState) -> Result<Busy<'_>, String> {
    if state.busy.compare_exchange(false,true,Ordering::AcqRel,Ordering::Acquire).is_err() {
        return Err("Update operation unavailable".into());
    }
    let guard = Busy(&state.busy);
    if state.installed.load(Ordering::Acquire) {
        return Err("Restart the application after installation".into());
    }
    Ok(guard)
}

fn config() -> Result<(Url, &'static str), String> {
    if cfg!(debug_assertions) { return Err("Signed release updates not configured".into()); }
    let endpoint = option_env!("THINKFRAME_UPDATE_MANIFEST").ok_or("Signed release updates not configured")?;
    let key = option_env!("THINKFRAME_UPDATE_PUBLIC_KEY").ok_or("Signed release updates not configured")?;
    let endpoint = Url::parse(endpoint).map_err(|_| "Invalid release configuration")?;
    if !trusted_https(&endpoint) || endpoint.path() == "/" || key.len() < 32 || key.len() > 4096 {
        return Err("Invalid release configuration".into());
    }
    Ok((endpoint,key))
}

fn trusted_https(url: &Url) -> bool {
    url.scheme() == "https" && url.host_str().is_some()
        && url.username().is_empty() && url.password().is_none()
        && url.fragment().is_none() && url.query().is_none()
        && !url.cannot_be_a_base() && url.as_str().len() <= 2048
}

async fn fetch(url: Url, limit: usize, timeout: Duration) -> Result<Option<Vec<u8>>,String> {
    let client = reqwest::Client::builder().https_only(true).no_proxy()
        .redirect(reqwest::redirect::Policy::none())
        .connect_timeout(Duration::from_secs(5)).timeout(timeout)
        .build().map_err(|_| "Release transport unavailable")?;
    let mut response = client.get(url).header("Accept-Encoding","identity").send().await
        .map_err(|_| "Release transport unavailable")?;
    if response.status().as_u16() == 204 { return Ok(None); }
    if response.status().as_u16() != 200 ||
       response.headers().get("content-encoding").map_or(false, |v| v.as_bytes() != b"identity") ||
       response.content_length().is_some_and(|size| size == 0 || size > limit as u64) {
        return Err("Invalid release response".into());
    }
    let mut bytes = Vec::new();
    while let Some(chunk) = response.chunk().await.map_err(|_| "Release transfer unavailable")? {
        if chunk.len() > limit.saturating_sub(bytes.len()) { return Err("Release exceeds size limit".into()); }
        bytes.extend_from_slice(&chunk);
    }
    if bytes.is_empty() { return Err("Empty release response".into()); }
    Ok(Some(bytes))
}

#[derive(Serialize)]
pub(crate) struct UpdateOffer { version: String, review: String }

#[tauri::command]
pub(crate) fn updates_configured(window: WebviewWindow) -> Result<bool,String> {
    super::local_launcher(&window)?;
    Ok(config().is_ok())
}

#[tauri::command]
pub(crate) async fn check_release(window: WebviewWindow, app: AppHandle,
    state: State<'_,UpdateState>) -> Result<Option<UpdateOffer>,String> {
    super::local_launcher(&window)?;
    let _busy = admission(&state)?;
    *state.pending.lock().map_err(|_| "Update state unavailable")? = None;
    let (endpoint,key) = config()?;
    let Some(raw) = fetch(endpoint.clone(),MAX_MANIFEST,Duration::from_secs(15)).await? else { return Ok(None); };
    let manifest = crate::receipt::decode(&raw).map_err(|_| "Invalid release metadata")?;
    let updater = app.updater_builder().pubkey(key).endpoints(vec![endpoint.clone()])
        .map_err(|_| "Invalid release configuration")?.build().map_err(|_| "Updater unavailable")?;
    // Treat fetched metadata as untrusted, like a restored manifest. This API
    // requires the artifact signature to bind the announced version.
    let Some(update) = updater.restore_update(manifest).map_err(|_| "Invalid release metadata")?
        else { return Ok(None); };
    if !trusted_https(&update.download_url) || update.download_url.origin() != endpoint.origin()
        || update.version.len() > 96 || update.signature.len() > 8192 {
        return Err("Release is outside the approved update origin".into());
    }
    // A second check can replace a candidate without changing its version.
    // Bind confirmation to the exact in-memory update and signature reviewed.
    let review = state.review.fetch_add(1, Ordering::Relaxed);
    let offer = UpdateOffer { version: update.version.clone(), review: review.to_string() };
    *state.pending.lock().map_err(|_| "Update state unavailable")? =
        Some(Pending { review, update, observed: Instant::now() });
    Ok(Some(offer))
}

#[tauri::command]
pub(crate) async fn install_release(window: WebviewWindow, app: AppHandle,
    state: State<'_,UpdateState>, version: String, review: String, confirmed: bool) -> Result<(),String> {
    super::local_launcher(&window)?;
    let _busy = admission(&state)?;
    config()?;
    if !confirmed || app.get_webview_window("workspace").is_some() {
        return Err("Close the workspace and explicitly confirm installation".into());
    }
    let pending = {
        let mut slot = state.pending.lock().map_err(|_| "Update state unavailable")?;
        let candidate = slot.as_ref().ok_or("Check for a release again")?;
        if candidate.review.to_string() != review || candidate.update.version != version {
            return Err("Release offer changed. Review the current offer.".into());
        }
        slot.take().ok_or("Check for a release again")?
    };
    if pending.observed.elapsed() >= PENDING_TTL {
        return Err("Release offer expired. Check again.".into());
    }
    let bytes = fetch(pending.update.download_url.clone(),MAX_PACKAGE,Duration::from_secs(180)).await?
        .ok_or("Release package unavailable")?;
    // Ensure no workspace was opened during the download. No automatic
    // restart on macOS/Linux; Windows may exit when its installer launches.
    if pending.observed.elapsed() >= PENDING_TTL || app.get_webview_window("workspace").is_some() {
        return Err("Close the workspace and check again".into());
    }
    pending.update.install(bytes).map_err(|_| "Signed update installation failed")?;
    state.installed.store(true,Ordering::Release);
    Ok(())
}
