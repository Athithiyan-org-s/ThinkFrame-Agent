//! One bounded, non-secret launcher preference record in the OS vault.
//! Never persist workspace authentication, API keys, prompts, or approved origin.
use serde::{Deserialize, Serialize};
use std::sync::Mutex;
use tauri::{State, WebviewWindow};

#[derive(Clone, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub(crate) struct Preferences {
    pub theme: String,
    pub font_size: u16,
}

impl Default for Preferences {
    fn default() -> Self { Self { theme: "system".into(), font_size: 16 } }
}

impl Preferences {
    fn validate(&self) -> Result<(), String> {
        if !matches!(self.theme.as_str(), "system" | "light" | "dark")
            || !matches!(self.font_size, 14 | 16 | 18 | 20) {
            return Err("Invalid launcher preferences".into());
        }
        Ok(())
    }
}

#[derive(Default)]
pub(crate) struct PreferencesLock(Mutex<()>);

fn entry() -> Result<keyring::Entry, String> {
    keyring::Entry::new("com.thinkframe.desktop", "launcher-preferences-v1")
        .map_err(|_| "Secure settings unavailable".into())
}

#[tauri::command]
pub(crate) async fn read_preferences(window: WebviewWindow, state: State<'_, PreferencesLock>)
    -> Result<Preferences, String> {
    super::local_launcher(&window)?;
    let _guard = state.0.lock().map_err(|_| "Secure settings unavailable")?;
    match entry()?.get_password() {
        Ok(value) => {
            if value.len() > 512 { return Err("Invalid saved preferences".into()); }
            let prefs: Preferences = serde_json::from_str(&value).map_err(|_| "Invalid saved preferences")?;
            prefs.validate()?;
            Ok(prefs)
        }
        Err(keyring::Error::NoEntry) => Ok(Preferences::default()),
        Err(_) => Err("Secure settings unavailable".into()),
    }
}

#[tauri::command]
pub(crate) async fn save_preferences(window: WebviewWindow, state: State<'_, PreferencesLock>, prefs: Preferences)
    -> Result<(), String> {
    super::local_launcher(&window)?;
    prefs.validate()?;
    let _guard = state.0.lock().map_err(|_| "Secure settings unavailable")?;
    let value = serde_json::to_string(&prefs).map_err(|_| "Invalid launcher preferences")?;
    entry()?.set_password(&value).map_err(|_| "Secure settings unavailable".into())
}

#[tauri::command]
pub(crate) async fn clear_preferences(window: WebviewWindow, state: State<'_, PreferencesLock>)
    -> Result<(), String> {
    super::local_launcher(&window)?;
    let _guard = state.0.lock().map_err(|_| "Secure settings unavailable")?;
    match entry()?.delete_credential() {
        Ok(()) | Err(keyring::Error::NoEntry) => Ok(()),
        Err(_) => Err("Secure settings unavailable".into()),
    }
}
