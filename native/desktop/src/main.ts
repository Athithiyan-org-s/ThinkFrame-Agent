import "./workspace";
import { fetchUserProviderPolicy, saveUserProviderPolicy, executeProviderChat } from "./provider-preferences";
import { invoke } from "@tauri-apps/api/core";
import "./style.css";

(window as unknown as Record<string, unknown>).thinkframeProviders = {
  fetchUserProviderPolicy,
  saveUserProviderPolicy,
  executeProviderChat,
};

const status = document.querySelector<HTMLParagraphElement>("#status")!;
const open = document.querySelector<HTMLButtonElement>("#open")!;
async function start() {
  try {
    const origin = await invoke<string>("workspace_origin");
    status.textContent = "Workspace address · " + origin;
    open.disabled = false;
  } catch {
    status.textContent = "Configure an approved ThinkFrame web origin before opening the workspace.";
  }
}
open.addEventListener("click", async () => {
  open.disabled = true;
  try {
    await invoke("open_workspace", {surface: document.querySelector<HTMLSelectElement>("#surface")!.value});
    status.textContent = "Workspace opened.";
  } catch {
    status.textContent = "Unable to open the configured workspace.";
  } finally {
    open.disabled = false;
  }
});
void start();


// The bundled launcher uses the OS-backed WebView file chooser. No path is
// passed to Rust, no filesystem IPC grant is needed, and no remote webview
// receives draft data. The selected bytes exist only in this view's memory.
const file = document.querySelector<HTMLInputElement>("#file")!;
const fileStatus = document.querySelector<HTMLParagraphElement>("#file-status")!;
const draft = document.querySelector<HTMLTextAreaElement>("#draft")!;
const selectDraft = document.querySelector<HTMLButtonElement>("#select-draft")!;
const clearDraft = document.querySelector<HTMLButtonElement>("#clear-draft")!;
const maxBytes = 32768;
let revision = 0;
function updateSelection() {
  selectDraft.disabled = !draft.value;
}
function clear() {
  revision++;
  file.value = "";
  draft.value = "";
  fileStatus.textContent = "Local draft cleared.";
  updateSelection();
}
file.addEventListener("change", async () => {
  const selected = file.files?.[0];
  const current = ++revision;
  if (!selected) return;
  // Do not overwrite an existing draft until a newly selected file is valid.
  file.value = "";
  if (selected.size < 1 || selected.size > maxBytes ||
      !/\.(txt|md|markdown|csv)$/i.test(selected.name)) {
    fileStatus.textContent = "Choose a supported UTF-8 text file no larger than 32 KiB.";
    return;
  }
  try {
    const bytes = await selected.arrayBuffer();
    if (current !== revision) return;
    if (bytes.byteLength !== selected.size || bytes.byteLength > maxBytes) throw Error();
    const content = new TextDecoder("utf-8", {fatal: true}).decode(bytes);
    if (content.includes("\0") || /[\u0001-\u0008\u000B\u000C\u000E-\u001F]/.test(content)) throw Error();
    draft.value = content;
    fileStatus.textContent = "Local file loaded (" + bytes.byteLength + " bytes). No upload performed.";
    updateSelection();
  } catch {
    if (current === revision) fileStatus.textContent = "The file is not supported UTF-8 text.";
  }
});
draft.addEventListener("input", () => {
  revision++;
  const bytes = new TextEncoder().encode(draft.value);
  if (bytes.length > maxBytes) {
    let end = maxBytes;
    while (end > 0 && (bytes[end] & 0xc0) === 0x80) end--;
    draft.value = new TextDecoder().decode(bytes.subarray(0,end));
    fileStatus.textContent = "Draft limited to 32 KiB.";
  }
  updateSelection();
});
selectDraft.addEventListener("click", () => {draft.focus();draft.select();});
clearDraft.addEventListener("click", clear);
window.addEventListener("pagehide", clear);


type Preferences = {theme: "system"|"light"|"dark"; font_size: 14|16|18|20};
const theme = document.querySelector<HTMLSelectElement>("#theme")!;
const fontSize = document.querySelector<HTMLSelectElement>("#font-size")!;
const prefsStatus = document.querySelector<HTMLParagraphElement>("#prefs-status")!;
const savePrefs = document.querySelector<HTMLButtonElement>("#save-prefs")!;
const resetPrefs = document.querySelector<HTMLButtonElement>("#reset-prefs")!;
function applyPreferences() {
  document.documentElement.dataset.theme = theme.value;
  document.documentElement.dataset.fontSize = fontSize.value;
}
theme.addEventListener("change",applyPreferences);
fontSize.addEventListener("change",applyPreferences);
function preferencesBusy(value:boolean) {
  theme.disabled=value;fontSize.disabled=value;savePrefs.disabled=value;resetPrefs.disabled=value;
}
async function readPreferences() {
  preferencesBusy(true);
  try {
    const prefs=await invoke<Preferences>("read_preferences");
    if(!["system","light","dark"].includes(prefs.theme)||![14,16,18,20].includes(prefs.font_size))throw Error();
    theme.value=prefs.theme;fontSize.value=String(prefs.font_size);
    applyPreferences();
    prefsStatus.textContent="Device preferences loaded.";
  }catch{prefsStatus.textContent="Secure store unavailable. You can change appearance for this session only.";}
  finally{preferencesBusy(false);}
}
savePrefs.addEventListener("click",async()=>{
  preferencesBusy(true);
  try {
    await invoke("save_preferences",{prefs:{theme:theme.value,font_size:Number(fontSize.value)}});
    prefsStatus.textContent="Device preferences saved in the OS secure store.";
  }catch{prefsStatus.textContent="Preferences not saved. No insecure fallback.";}
  finally{preferencesBusy(false);}
});
resetPrefs.addEventListener("click",async()=>{
  preferencesBusy(true);
  try{
    await invoke("clear_preferences");
    theme.value="system";fontSize.value="16";applyPreferences();
    prefsStatus.textContent="Saved preferences cleared.";
  }catch{prefsStatus.textContent="Unable to clear saved preferences.";}
  finally{preferencesBusy(false);}
});
void readPreferences();

const checkUpdate=document.querySelector<HTMLButtonElement>("#check-update")!;
const updateStatus=document.querySelector<HTMLParagraphElement>("#update-status")!;
const installPanel=document.querySelector<HTMLDivElement>("#install-panel")!;
const installUpdate=document.querySelector<HTMLButtonElement>("#install-update")!;
const confirmUpdate=document.querySelector<HTMLInputElement>("#confirm-update")!;
type UpdateOffer = {version:string; review:string};
let offered:UpdateOffer|null=null;
function resetOffer(){
  offered=null;confirmUpdate.checked=false;installUpdate.disabled=true;installPanel.hidden=true;
}
confirmUpdate.addEventListener("change",()=>{installUpdate.disabled=!offered||!confirmUpdate.checked;});
checkUpdate.addEventListener("click",async()=>{
  resetOffer();checkUpdate.disabled=true;
  try{
    const result=await invoke<UpdateOffer|null>("check_release");
    if(result===null){updateStatus.textContent="No newer signed-release candidate announced.";return;}
    if(typeof result.version!=="string"||!result.version||result.version.length>96||
       typeof result.review!=="string"||!/^\d{1,20}$/.test(result.review))throw Error();
    offered=result;
    updateStatus.textContent="Release candidate "+offered.version+" announced. Signature will be checked before installation.";
    installPanel.hidden=false;
  }catch{updateStatus.textContent="Release check unavailable.";}
  finally{checkUpdate.disabled=false;}
});
installUpdate.addEventListener("click",async()=>{
  if(!offered||!confirmUpdate.checked)return;
  const {version, review}=offered;
  resetOffer();checkUpdate.disabled=true;open.disabled=true;
  updateStatus.textContent="Downloading and verifying the selected signed release…";
  try{
    await invoke("install_release",{version,review,confirmed:true});
    updateStatus.textContent="Update installed. Close and reopen ThinkFrame.";
  }catch{
    updateStatus.textContent="Update not confirmed. Close workspace windows and check again.";
    checkUpdate.disabled=false;
    void start();
  }
});
void invoke<boolean>("updates_configured").then(enabled=>{
  checkUpdate.disabled=!enabled;
  updateStatus.textContent=enabled?"Check for a signed release when you are ready.":"Signed updates are not enabled in this build.";
}).catch(()=>{updateStatus.textContent="Signed updates are unavailable.";});

const clearWorkspace = document.querySelector<HTMLButtonElement>("#clear-workspace")!;
const confirmClear = document.querySelector<HTMLInputElement>("#confirm-clear")!;
const clearStatus = document.querySelector<HTMLParagraphElement>("#clear-status")!;
confirmClear.addEventListener("change", () => {
  clearWorkspace.disabled = !confirmClear.checked;
});
clearWorkspace.addEventListener("click", async () => {
  if (!confirmClear.checked || open.disabled || installUpdate.disabled === false) {
    clearStatus.textContent = "Finish or cancel any pending launch or update before clearing data.";
    return;
  }
  clearWorkspace.disabled = true;
  confirmClear.checked = false;
  confirmClear.disabled = open.disabled = true;
  try {
    await invoke("clear_workspace_data", { confirmed: true });
    clearStatus.textContent = "Local browsing data cleared. Server sessions are managed separately.";
  } catch {
    clearStatus.textContent = "Could not confirm removal. Make sure the workspace is open and try again.";
  } finally {
    confirmClear.disabled = open.disabled = false;
  }
});
