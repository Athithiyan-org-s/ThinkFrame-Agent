#![cfg_attr(not(debug_assertions), windows_subsystem = "windows")]

use tauri::{AppHandle, Manager, WebviewUrl, WebviewWindow, WebviewWindowBuilder};
use tauri::webview::NewWindowResponse;
use url::Url;
mod preferences;
mod receipt;
mod session;
#[cfg(feature = "signed-updates")]
mod updates;

fn configured_origin() -> Result<Url, String> {
    let value = std::env::var("THINKFRAME_DESKTOP_WEB_ORIGIN")
        .map_err(|_| "Workspace origin not configured")?;
    let url = Url::parse(&value).map_err(|_| "Invalid workspace origin")?;
    let local = url.scheme() == "http" && url.host_str() == Some("127.0.0.1") &&
        url.port().is_some() && std::env::var("THINKFRAME_DESKTOP_LOCAL_PREVIEW").as_deref() == Ok("true");
    if (!local && url.scheme() != "https") || url.host_str().is_none() ||
        !url.username().is_empty() || url.password().is_some() ||
        url.path() != "/" || url.query().is_some() || url.fragment().is_some() {
        return Err("Only an approved HTTPS or explicit loopback origin is allowed".into());
    }
    Ok(url)
}

fn local_launcher(window: &WebviewWindow) -> Result<(), String> {
    if window.label() != "launcher" {
        return Err("Native bridge is restricted to the launcher".into());
    }
    Ok(())
}

#[tauri::command]
fn workspace_origin(window: WebviewWindow) -> Result<String, String> {
    local_launcher(&window)?;
    Ok(configured_origin()?.origin().ascii_serialization())
}

#[tauri::command]
async fn open_workspace(window: WebviewWindow, app: AppHandle, surface: Option<String>) -> Result<(), String> {
    local_launcher(&window)?;
    #[cfg(feature = "signed-updates")]
    let update_state = app.state::<updates::UpdateState>();
    #[cfg(feature = "signed-updates")]
    let _update_guard = updates::admission(&update_state)?;
    let mut url = configured_origin()?;
    let path = match surface.as_deref() {
        None | Some("home") => "/",
        Some("local") => "/app/local-ai",
        Some("projects") => "/app/projects",
        Some("library") => "/app/library",
        Some("objectives") => "/app/objectives",
        Some("marketplace") => "/app/marketplace",
        Some("agents") => "/app/agents",
        Some("approvals") => "/app/approvals",
        Some("chat") => "/app/chat",
        Some("compare") => "/app/compare",
        Some("knowledge") => "/app/knowledge",
        Some("workflows") => "/app/workflows",
        Some("media") => "/app/media",
        Some("research") => "/app/research",
        Some("coding") => "/app/coding",
        Some("documents") => "/app/documents",
        Some("data") => "/app/data",
        Some("creative") => "/app/creative",
        Some("integrations") => "/app/integrations",
        Some("activity") => "/app/activity",
        Some("models") => "/app/models",
        Some("team") => "/app/team",
        Some("agent-teams") => "/app/agent-teams",
        Some("workspaces") => "/app/workspaces",
        Some("ai-settings") => "/app/ai-settings",
        Some("profile") => "/app/profile",
        Some("account-settings") => "/app/account-settings",
        Some("settings") => "/app/settings",
        _ => return Err("Unsupported workspace surface".into()),
    };
    url.set_path(path);
    if let Some(existing) = app.get_webview_window("workspace") {
        if path != "/" {
            existing.navigate(url).map_err(|_| "Workspace unavailable")?;
        }
        existing.set_focus().map_err(|_| "Workspace unavailable")?;
        return Ok(());
    }
    let allowed = url.origin();
    WebviewWindowBuilder::new(&app, "workspace", WebviewUrl::External(url))
        .title("ThinkFrame Workspace")
        .inner_size(1200.0, 820.0)
        .on_navigation(move |destination| destination.origin() == allowed)
        .on_new_window(|_, _| NewWindowResponse::Deny)
        .build().map_err(|_| "Workspace unavailable")?;
    Ok(())
}

#[tauri::command]
async fn open_connector(window: WebviewWindow, app: AppHandle, state: tauri::State<'_,session::DesktopSession>,
    actor: String, workspace: String, connector: String, intent: String, revision: u32,
    credential_revision: Option<u32>) -> Result<(), String> {
    local_launcher(&window)?;
    #[cfg(feature = "signed-updates")]
    let update_state = app.state::<updates::UpdateState>();
    #[cfg(feature = "signed-updates")]
    let _update_guard = updates::admission(&update_state)?;
    #[cfg(not(feature = "signed-updates"))]
    let _ = app;
    if !matches!(connector.as_str(),"github"|"orcid") || !matches!(intent.as_str(),"connect"|"reauthorize")
        || revision>2147483646 || credential_revision.is_some_and(|value|value>2147483646)
        || (intent=="reauthorize" && (connector!="github" || credential_revision.is_none()))
        || (intent=="connect" && credential_revision.is_some()){
        return Err("Invalid connection handoff".into());
    }
    let view=session::desktop_request(window,state,actor.clone(),"connectors".into(),Some(workspace.clone()),
        serde_json::json!({"connector_id":connector,"offset":0})).await?;
    let entries=view["entries"].as_array().ok_or("Connection unavailable")?;
    if view["workspace_id"]!=workspace || view["actor_id"]!=actor || entries.len()!=1
        || entries[0]["id"]!=connector || entries[0]["connection"]["revision"]!=revision
        || entries[0]["definition"]["operator_enabled"]!=true
        || (intent=="reauthorize" && entries[0]["connection"]["credential_revision"].as_u64()!=credential_revision.map(u64::from)){
        return Err("Read the current connection before opening authorization".into());
    }
    let mut url=configured_origin()?;
    if url.scheme()!="https"{return Err("An approved HTTPS browser origin is required".into());}
    url.set_path("/app/integrations");
    url.query_pairs_mut().append_pair("connector",&connector).append_pair("intent",&intent)
        .append_pair("workspace_id",&workspace).append_pair("actor_id",&actor)
        .append_pair("revision",&revision.to_string());
    if let Some(value)=credential_revision{url.query_pairs_mut().append_pair("credential_revision",&value.to_string());}
    // The system browser owns the provider cookie and callback. No native token,
    // key, provider URL or arbitrary destination is accepted across this bridge.
    #[cfg(target_os = "windows")]
    let mut command={let mut value=std::process::Command::new("rundll32.exe");value.arg("url.dll,FileProtocolHandler");value};
    #[cfg(target_os = "macos")]
    let mut command={let mut value=std::process::Command::new("/usr/bin/open");value.arg("--");value};
    #[cfg(target_os = "linux")]
    let mut command=std::process::Command::new("xdg-open");
    #[cfg(not(any(target_os = "windows", target_os = "macos", target_os = "linux")))]
    return Err("Browser handoff unavailable on this platform".into());
    #[cfg(any(target_os = "windows", target_os = "macos", target_os = "linux"))]
    {
        let mut child=command.arg(url.as_str()).stdin(std::process::Stdio::null())
            .stdout(std::process::Stdio::null()).stderr(std::process::Stdio::null())
            .spawn().map_err(|_|"Browser handoff unavailable")?;
        std::thread::spawn(move||{let _=child.wait();});
        Ok(())
    }
}

#[cfg(not(feature = "signed-updates"))]
#[tauri::command]
fn updates_configured(window: WebviewWindow) -> Result<bool,String> {
    local_launcher(&window)?;
    Ok(false)
}

#[tauri::command]
async fn clear_workspace_data(window: WebviewWindow, app: AppHandle, confirmed: bool) -> Result<(), String> {
    local_launcher(&window)?;
    if !confirmed { return Err("Confirmation required".into()); }
    #[cfg(feature = "signed-updates")]
    let update_state = app.state::<updates::UpdateState>();
    #[cfg(feature = "signed-updates")]
    let _update_guard = updates::admission(&update_state)?;
    let workspace = app.get_webview_window("workspace").ok_or("Open the workspace first")?;
    workspace.hide().map_err(|_| "Unable to hide workspace")?;
    if workspace.clear_all_browsing_data().is_err() {
        let _ = workspace.show();
        return Err("Unable to clear browser data".into());
    }
    workspace.destroy().map_err(|_| "Unable to close the workspace")?;
    Ok(())
}

fn main() {
    let builder = tauri::Builder::default().manage(session::DesktopSession::default()).manage(preferences::PreferencesLock::default());
    #[cfg(feature = "signed-updates")]
    let builder = builder
        .plugin(tauri_plugin_updater::Builder::new().build())
        .manage(updates::UpdateState::default())
        .invoke_handler(tauri::generate_handler![
        session::desktop_auth,session::desktop_request,session::desktop_notify,session::desktop_stream,
            workspace_origin, open_workspace, open_connector, clear_workspace_data,
            preferences::read_preferences,preferences::save_preferences,preferences::clear_preferences,
            updates::updates_configured,updates::check_release,updates::install_release
        ]);
    #[cfg(not(feature = "signed-updates"))]
    let builder = builder.invoke_handler(tauri::generate_handler![
        session::desktop_auth,session::desktop_request,session::desktop_notify,session::desktop_stream,
        workspace_origin,open_workspace,open_connector,clear_workspace_data,preferences::read_preferences,
        preferences::save_preferences,preferences::clear_preferences,updates_configured
    ]);
    builder.run(tauri::generate_context!()).expect("ThinkFrame desktop runtime unavailable");
}
