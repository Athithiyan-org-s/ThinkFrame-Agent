// Local launcher only. No bearer, refresh token, arbitrary URL or headers over IPC.
#[path="media.rs"]
mod media;
use reqwest::{Client,RequestBuilder,redirect::Policy};
use serde_json::{Value,json};
use std::sync::atomic::{AtomicU64,Ordering};
use std::time::{Duration,Instant};
use tauri::{State,WebviewWindow,async_runtime::Mutex};
use url::Url;

struct Tokens {
    access:String,
    refresh:String,
    actor:String,
    target:String,
    expires:Instant,
    persistent:bool,
}
#[derive(Default)]
pub(crate) struct DesktopSession(Mutex<Option<Tokens>>,AtomicU64);

struct Service {
    auth:String,
    api:String,
    public_key:String,
    http:Client,
}
const UNAVAILABLE:&str="Service unavailable. Check activity before retrying.";
const INVALID:&str="Sign in again";
const SECURE:&str="Secure storage unavailable";

fn origin(key:&str)->Result<String,String>{
    let url=Url::parse(&std::env::var(key).map_err(|_|"Origin missing")?).map_err(|_|"Invalid origin")?;
    if url.scheme()!="https" || !url.username().is_empty() || url.password().is_some()
        || url.path()!="/" || url.query().is_some() || url.fragment().is_some() || url.host_str().is_none(){
        return Err("Approved HTTPS origins required".into());
    }
    Ok(url.origin().ascii_serialization())
}

fn transition_digest(value:&str)->bool{
    value.len()==64 && value.bytes().all(|b|b.is_ascii_digit() || (b'a'..=b'f').contains(&b))
}

fn uuid(s:&str)->bool{
    s.len()==36 && s.bytes().enumerate().all(|(i,b)| if [8,13,18,23].contains(&i){b==b'-'}
        else {b.is_ascii_hexdigit() && !b.is_ascii_uppercase()})
}

fn audit_fields(value:&Value,expected:&[&str])->bool{
    value.as_object().is_some_and(|fields|fields.len()==expected.len()
        && fields.keys().all(|key|expected.contains(&key.as_str())))
}
fn audit_timestamp(value:&Value)->bool{
    let Some(text)=value.as_str().filter(|text|(20..=40).contains(&text.len()) && text.is_ascii()) else{return false;};
    let bytes=text.as_bytes();
    if !bytes[..19].iter().enumerate().all(|(index,byte)|match index{
        4|7=>*byte==b'-',10=>*byte==b'T',13|16=>*byte==b':',_=>byte.is_ascii_digit()
    }){return false;}
    let mut zone=&text[19..];
    if zone.starts_with('.'){
        let digits=zone[1..].bytes().take_while(|byte|byte.is_ascii_digit()).count();
        if !(1..=6).contains(&digits){return false;}zone=&zone[digits+1..];
    }
    zone=="Z" || zone.len()==6 && matches!(zone.as_bytes()[0],b'+'|b'-') && zone.as_bytes()[3]==b':'
        && [1,2,4,5].iter().all(|index|zone.as_bytes()[*index].is_ascii_digit())
}
fn audit_query(payload:&Value,workspace:&str)->Result<(String,Vec<(String,String)>),String>{
    let keys=["scope","organization_id","selected_workspace_id","from_created_at","to_created_at","category","limit","before_created_at","before_id"];
    if !audit_fields(payload,&keys){return Err(INVALID.into());}
    let limit=payload["limit"].as_u64().filter(|value|(1..=100).contains(value)).ok_or(INVALID)?;
    let mut query=vec![("limit".into(),limit.to_string())];
    if payload["before_id"].is_null()!=payload["before_created_at"].is_null(){return Err(INVALID.into());}
    if !payload["before_id"].is_null(){
        let id=payload["before_id"].as_str().filter(|id|uuid(id)).ok_or(INVALID)?;
        if !audit_timestamp(&payload["before_created_at"]){return Err(INVALID.into());}
        query.push(("before_id".into(),id.into()));query.push(("before_created_at".into(),payload["before_created_at"].as_str().ok_or(INVALID)?.into()));
    }
    if !payload["category"].is_null(){
        let category=payload["category"].as_str().filter(|value|!value.is_empty() && value.len()<=32
            && value.as_bytes()[0].is_ascii_lowercase()
            && value.bytes().all(|byte|byte.is_ascii_lowercase()||byte.is_ascii_digit())).ok_or(INVALID)?;
        query.push(("category".into(),category.into()));
    }
    match payload["scope"].as_str(){
        Some("workspace")=>{
            if keys[1..5].iter().any(|key|!payload[*key].is_null()){return Err(INVALID.into());}
            Ok((format!("/v1/workspaces/{workspace}/activity"),query))
        }
        Some("organization")=>{
            let organization=payload["organization_id"].as_str().filter(|id|uuid(id)).ok_or(INVALID)?;
            if !audit_timestamp(&payload["from_created_at"]) || !audit_timestamp(&payload["to_created_at"]){return Err(INVALID.into());}
            query.push(("from_created_at".into(),payload["from_created_at"].as_str().ok_or(INVALID)?.into()));
            query.push(("to_created_at".into(),payload["to_created_at"].as_str().ok_or(INVALID)?.into()));
            if !payload["selected_workspace_id"].is_null(){
                if payload["selected_workspace_id"]!=workspace{return Err(INVALID.into());}
                query.push(("workspace_id".into(),workspace.into()));
            }
            Ok((format!("/v1/organizations/{organization}/activity"),query))
        }
        _=>Err(INVALID.into())
    }
}
fn audit_scope(value:&Value,workspace:&str,payload:&Value)->Result<Vec<String>,String>{
    let rows=value["workspaces"].as_array().filter(|rows|rows.len()<=1000).ok_or(UNAVAILABLE)?;
    let mut identities=std::collections::BTreeSet::new();let mut eligible=std::collections::BTreeSet::new();let mut anchor=false;
    let organization=payload["organization_id"].as_str();
    for row in rows{
        let id=row["workspace_id"].as_str().filter(|id|uuid(id)).ok_or(UNAVAILABLE)?;
        if !identities.insert(id) || row["status"]!="active" || !matches!(row["role"].as_str(),Some("owner"|"admin"|"manager"|"member"|"viewer")){
            return Err(UNAVAILABLE.into());
        }
        let administrator=matches!(row["role"].as_str(),Some("owner"|"admin"));
        if !row["workspaces"].is_null() && row["workspaces"]["id"]!=id{return Err(UNAVAILABLE.into());}
        if id==workspace{
            if !administrator{return Err(INVALID.into());}anchor=true;
            if organization.is_some() && (row["workspaces"]["kind"]!="organization" || row["workspaces"]["organization_id"].as_str()!=organization){return Err(INVALID.into());}
        }
        if organization.is_some() && administrator && row["workspaces"]["kind"]=="organization"
            && row["workspaces"]["organization_id"].as_str()==organization{eligible.insert(id.to_string());}
    }
    if !anchor{return Err(INVALID.into());}
    if organization.is_none() || !payload["selected_workspace_id"].is_null(){return Ok(vec![workspace.to_string()]);}
    if eligible.is_empty() || eligible.len()>100{return Err("Select one workspace to narrow organization activity".into());}
    Ok(eligible.into_iter().collect())
}
fn audit_page(value:&Value,scope:&[String],limit:usize,category:Option<&str>)->Result<(),String>{
    if !audit_fields(value,&["events","next_cursor"]){return Err(UNAVAILABLE.into());}
    let rows=value["events"].as_array().filter(|rows|rows.len()<=limit).ok_or(UNAVAILABLE)?;
    let mut seen=std::collections::BTreeSet::new();
    for row in rows{
        if !audit_fields(row,&["id","actor_user_id","workspace_id","event_type","created_at"]){return Err(UNAVAILABLE.into());}
        let id=row["id"].as_str().filter(|id|uuid(id)).ok_or(UNAVAILABLE)?;
        let workspace=row["workspace_id"].as_str().ok_or(UNAVAILABLE)?;
        let kind=row["event_type"].as_str().filter(|value|!value.is_empty() && value.len()<=128
            && value.bytes().all(|byte|byte.is_ascii_alphanumeric()||b"_.:-".contains(&byte))).ok_or(UNAVAILABLE)?;
        if !seen.insert(id) || !scope.iter().any(|id|id==workspace) || category.is_some_and(|prefix|!kind.strip_prefix(prefix).is_some_and(|suffix|suffix.starts_with('.'))) || !audit_timestamp(&row["created_at"])
            || !row["actor_user_id"].is_null() && !row["actor_user_id"].as_str().is_some_and(uuid){return Err(UNAVAILABLE.into());}
    }
    if !value["next_cursor"].is_null(){
        let cursor=&value["next_cursor"];
        if !audit_fields(cursor,&["created_at","id"]) || rows.len()!=limit || !audit_timestamp(&cursor["created_at"])
            || !cursor["id"].as_str().is_some_and(uuid) || rows.last().is_none_or(|row|row["id"]!=cursor["id"] || row["created_at"]!=cursor["created_at"]){return Err(UNAVAILABLE.into());}
    }
    Ok(())
}

async fn read(request:RequestBuilder,max:usize)->Result<Value,String>{
    let response=request.send().await.map_err(|_|UNAVAILABLE)?;
    read_response(response,max).await
}

async fn read_response(mut response:reqwest::Response,max:usize)->Result<Value,String>{
    if response.status().as_u16()==401 {return Err(INVALID.into());}
    if !response.status().is_success() || response.content_length().is_some_and(|n| n>max as u64)
        || response.headers().get("content-type").and_then(|h|h.to_str().ok())
            .and_then(|s|s.split(';').next())!=Some("application/json"){
        return Err(UNAVAILABLE.into());
    }
    let mut bytes=Vec::new();
    while let Some(part)=response.chunk().await.map_err(|_|UNAVAILABLE)?{
        if bytes.len()+part.len()>max{return Err(UNAVAILABLE.into());}
        bytes.extend_from_slice(&part);
    }
    crate::receipt::decode(&bytes).map_err(|_|UNAVAILABLE.into())
}

impl Service {
    fn new()->Result<Self,String>{
        let public_key=std::env::var("THINKFRAME_DESKTOP_SUPABASE_PUBLISHABLE_KEY").map_err(|_|"Missing public key")?;
        if !public_key.starts_with("sb_publishable_") || public_key.len()>512{return Err("Public Auth key required".into());}
        let http=Client::builder().redirect(Policy::none()).https_only(true).no_proxy()
            .timeout(Duration::from_secs(35)).connect_timeout(Duration::from_secs(6))
            .build().map_err(|_|UNAVAILABLE)?;
        Ok(Self{auth:origin("THINKFRAME_DESKTOP_SUPABASE_ORIGIN")?,
            api:origin("THINKFRAME_DESKTOP_API_ORIGIN")?,public_key,http})
    }
    fn target(&self)->String{format!("{} | {}",self.auth,self.api)}
    fn entry(&self)->Result<keyring::Entry,String>{
        keyring::Entry::new("com.thinkframe.desktop.refresh.v1",&self.target()).map_err(|_|SECURE.into())
    }
    fn clear(&self)->Result<(),String>{
        match self.entry()?.delete_credential(){
            Ok(())|Err(keyring::Error::NoEntry)=>Ok(()),
            _=>Err(SECURE.into())
        }
    }
    async fn exchange(&self,grant:&str,payload:Value,persistent:bool,expected:Option<&str>)->Result<Tokens,String>{
        let value=read(self.http.post(format!("{}/auth/v1/token?grant_type={}",self.auth,grant))
            .header("apikey",&self.public_key).json(&payload),65536).await?;
        self.tokens(value,persistent,expected)
    }
    fn tokens(&self,value:Value,persistent:bool,expected:Option<&str>)->Result<Tokens,String>{
        let access=value["access_token"].as_str().ok_or(INVALID)?;
        let refresh=value["refresh_token"].as_str().ok_or(INVALID)?;
        let actor=value["user"]["id"].as_str().ok_or(INVALID)?;
        let ttl=value["expires_in"].as_u64().ok_or(INVALID)?;
        if !uuid(actor) || expected.is_some_and(|id|id!=actor) || !(60..=86400).contains(&ttl)
            || !(16..=16384).contains(&access.len()) || !(8..=2048).contains(&refresh.len())
            || value["user"]["email_confirmed_at"].as_str().is_none(){return Err(INVALID.into());}
        if persistent{
            self.entry()?.set_password(&json!({"actor":actor,"refresh":refresh}).to_string()).map_err(|_|SECURE)?;
        }
        Ok(Tokens{access:access.into(),refresh:refresh.into(),actor:actor.into(),target:self.target(),
            expires:Instant::now()+Duration::from_secs(ttl-30),persistent})
    }
}

#[tauri::command]
pub(crate) async fn desktop_auth(window:WebviewWindow,state:State<'_,DesktopSession>,
    action:String,email:Option<String>,password:Option<String>,remember:Option<bool>)->Result<Value,String>{
    super::local_launcher(&window)?;
    let mut saved=state.0.lock().await;
    let service=Service::new()?;
    if action=="configuration" {return Ok(json!({"auth":service.auth,"api":service.api}));}
    if action=="logout" {
        state.1.fetch_add(1,Ordering::SeqCst);
        let prior=saved.take();
        let mut revoked=false;
        let cleared=service.clear().is_ok();
        if let Some(old)=prior.filter(|t|t.target==service.target()){
            revoked=service.http.post(format!("{}/auth/v1/logout?scope=local",service.auth))
                .header("apikey",&service.public_key).bearer_auth(old.access).send().await
                .is_ok_and(|r|r.status().is_success());
        }
        return Ok(json!({"revoked":revoked,"cleared":cleared}));
    }
    if saved.is_some(){return Err("Sign out before changing accounts".into());}
    let session=match action.as_str(){
        "login"=>{
            let name=email.ok_or(INVALID)?;
            let secret=password.ok_or(INVALID)?;
            if name.len()>320 || secret.len()>1024 || secret.is_empty(){return Err(INVALID.into());}
            service.exchange("password",json!({"email":name,"password":secret}),remember==Some(true),None).await?
        }
        "resume"=>{
            let item:Value=serde_json::from_str(&service.entry()?.get_password().map_err(|_|SECURE)?).map_err(|_|SECURE)?;
            service.clear()?;
            service.exchange("refresh_token",json!({"refresh_token":item["refresh"].as_str().ok_or(INVALID)?}),
                true,Some(item["actor"].as_str().ok_or(INVALID)?)).await?
        }
        _=>return Err(INVALID.into())
    };
    let reply=json!({"actor":session.actor});
    *saved=Some(session);
    Ok(reply)
}

#[tauri::command]
pub(crate) async fn desktop_request(window:WebviewWindow,state:State<'_,DesktopSession>,
    actor:String,resource:String,workspace:Option<String>,mut payload:Value)->Result<Value,String>{
    super::local_launcher(&window)?;
    let service=Service::new()?;
    let mut saved=state.0.lock().await;
    let session=saved.as_ref().ok_or(INVALID)?;
    if session.target!=service.target() || session.actor!=actor{return Err(INVALID.into());}
    if Instant::now()>=session.expires {
        let old=saved.take().ok_or(INVALID)?;
        if old.persistent{service.clear()?;}
        *saved=Some(service.exchange("refresh_token",json!({"refresh_token":old.refresh}),old.persistent,Some(&actor)).await?);
    }
    let token=&saved.as_ref().ok_or(INVALID)?.access;
    let identity=read(service.http.get(format!("{}/auth/v1/user",service.auth)).header("apikey",&service.public_key)
        .bearer_auth(token),65536).await?;
    if identity["id"]!=actor || !identity["email_confirmed_at"].is_string(){return Err(INVALID.into());}
    if resource=="sessionSecurity" {
        use base64::{Engine,engine::general_purpose::URL_SAFE_NO_PAD};
        let factors:Vec<&str>=identity["factors"].as_array().into_iter().flatten()
            .filter(|f|f["factor_type"]=="totp" && f["status"]=="verified")
            .filter_map(|f|f["id"].as_str().filter(|id|uuid(id))).collect();
        if payload==json!({}) {return Ok(json!({"factors":factors}));}
        let factor=payload["factor"].as_str().filter(|id|factors.contains(id)).ok_or(INVALID)?;
        let code=payload["code"].as_str().filter(|v|v.len()==6 && v.bytes().all(|c|c.is_ascii_digit())).ok_or(INVALID)?;
        let others=payload["others"].as_bool().ok_or(INVALID)?;
        if payload.as_object().ok_or(INVALID)?.len()!=3 {return Err(INVALID.into());}
        let path=format!("{}/auth/v1/factors/{}",service.auth,factor);
        let challenge=read(service.http.post(format!("{}/challenge",path)).header("apikey",&service.public_key)
            .bearer_auth(token).json(&json!({})),65536).await?;
        let id=challenge["id"].as_str().filter(|id|uuid(id)).ok_or(INVALID)?;
        let result=read(service.http.post(format!("{}/verify",path)).header("apikey",&service.public_key)
            .bearer_auth(token).json(&json!({"challenge_id":id,"code":code})),65536).await?;
        let access=result["access_token"].as_str().ok_or(INVALID)?;
        let user=read(service.http.get(format!("{}/auth/v1/user",service.auth)).header("apikey",&service.public_key)
            .bearer_auth(access),65536).await?;
        let bytes=URL_SAFE_NO_PAD.decode(access.split('.').nth(1).ok_or(INVALID)?).map_err(|_|INVALID)?;
        let claims=crate::receipt::decode(&bytes).map_err(|_|INVALID)?;
        if user["id"]!=actor || claims["sub"]!=actor || claims["aal"]!="aal2" {return Err(INVALID.into());}
        let persistent=saved.as_ref().ok_or(INVALID)?.persistent;
        let next=service.tokens(result,persistent,Some(&actor))?;
        *saved=Some(next);
        if others {
            let response=service.http.post(format!("{}/auth/v1/logout?scope=others",service.auth))
                .header("apikey",&service.public_key).bearer_auth(&saved.as_ref().ok_or(INVALID)?.access)
                .send().await.map_err(|_|UNAVAILABLE)?;
            if !response.status().is_success(){return Err(UNAVAILABLE.into());}
        }
        return Ok(json!({"verified":true,"others":others}));
    }
    if resource=="workspaces"{
        let result=read(service.http.get(format!("{}/v1/workspaces",service.api)).bearer_auth(token),1048576).await?;
        let rows=result["workspaces"].as_array().ok_or(UNAVAILABLE)?;
        if rows.len()>1000 || !rows.iter().all(|row|row["status"]=="active" &&
            row["workspace_id"].as_str().is_some_and(uuid)){return Err(UNAVAILABLE.into());}
        return Ok(result);
    }
    let w=workspace.filter(|id|uuid(id)).ok_or(INVALID)?;
    if resource=="privateMedia"{return media::transfer(&service,token,&w,&actor,payload).await;}
    if resource=="auditActivity"{
        let (path,query)=audit_query(&payload,&w)?;
        let memberships=read(service.http.get(format!("{}/v1/workspaces",service.api)).bearer_auth(token),1048576).await?;
        let scope=audit_scope(&memberships,&w,&payload)?;
        let page=read(service.http.get(format!("{}{}",service.api,path)).query(&query).bearer_auth(token),262144).await?;
        audit_page(&page,&scope,payload["limit"].as_u64().ok_or(INVALID)? as usize,payload["category"].as_str())?;
        let latest=read(service.http.get(format!("{}/v1/workspaces",service.api)).bearer_auth(token),1048576).await?;
        if audit_scope(&latest,&w,&payload)?!=scope{return Err("Audit scope changed. Read a new first page".into());}
        // This wrapper records the authenticated native read context. It is not
        // a new server event, execution receipt or authorization grant.
        return Ok(json!({"schema":"thinkframe.native-audit-page.v1","actor_id":actor,"workspace_id":w,
            "organization_id":payload["organization_id"],"command":payload,"scope_workspaces":scope,"page":page}));
    }
    if resource=="dataContext" && matches!(payload["operation"].as_str(),Some("profile_csv"|"group_csv")) {
        let grouped=payload["operation"]=="group_csv";
        let fields=payload.as_object().ok_or(INVALID)?;
        let mut allowed=vec!["request_id","operation","data_csv","consent"];
        if grouped {allowed.extend(["group_by","measure"]);}
        if fields.len()!=allowed.len() || fields.keys().any(|key|!allowed.contains(&key.as_str()))
            || payload["consent"]!=true{return Err(INVALID.into());}
        let request_id=payload["request_id"].as_str().filter(|value|uuid(value)).ok_or(INVALID)?;
        let csv=payload["data_csv"].as_str().filter(|value|!value.is_empty()
            && value.len()<=16384 && !value.contains('\0')).ok_or(INVALID)?;
        let mut command=json!({"workspace_id":w,"operation":payload["operation"],"csv":csv});
        if grouped {
            for key in ["group_by","measure"] {
                let header=payload[key].as_str().filter(|v|!v.is_empty() && v.len()<=40 && !v.chars().any(char::is_control)).ok_or(INVALID)?;
                command[key]=json!(header);
            }
        }
        let result=read(service.http.post(format!("{}/v1/library",service.api))
            .bearer_auth(token).header("X-Request-ID",request_id.replace('-',""))
            .timeout(Duration::from_secs(15)).json(&command),if grouped {196608} else {16384}).await?;
        return Ok(json!({"schema":"thinkframe.native-profile.v1","workspace_id":w,
            "actor_id":actor,"request_id":request_id,"profile":result}));
    }
    if resource=="dataContext"{
        let fields=payload.as_object().ok_or(INVALID)?;
        let allowed=["request_id","prompt","data_csv","max_output_tokens","consent"];
        if fields.len()!=allowed.len() || fields.keys().any(|key|!allowed.contains(&key.as_str()))
            || payload["consent"]!=true{return Err(INVALID.into());}
        let request_id=payload["request_id"].as_str().filter(|value|uuid(value)).ok_or(INVALID)?;
        let prompt=payload["prompt"].as_str().filter(|value|!value.trim().is_empty()
            && value.len()<=4000 && !value.contains('\0')).ok_or(INVALID)?;
        let csv=payload["data_csv"].as_str().filter(|value|!value.is_empty()
            && value.len()<=16384 && !value.contains('\0')).ok_or(INVALID)?;
        let max_output=payload["max_output_tokens"].as_u64().filter(|value|(1..=512).contains(value)).ok_or(INVALID)?;
        // Only the reviewed CSV task is constructed here. Python profiles the
        // data and admits local processing; no retrieval or tool grant is added.
        let command=json!({"workspace_id":w,"mode":"chat","task":"data","data_csv":csv,
            "messages":[{"role":"user","content":prompt}],"max_output_tokens":max_output,
            "use_documents":false,"use_memories":false});
        let result=read(service.http.post(format!("{}/v1/local/context-chat",service.api))
            .bearer_auth(token).header("X-Request-ID",request_id.replace('-',""))
            .timeout(Duration::from_secs(125)).json(&command),262144).await?;
        if result["documents"].as_array().is_none_or(|items|!items.is_empty())
            || result["memory_ids"].as_array().is_none_or(|items|!items.is_empty())
            || !result["tool_activity"].is_null() || !result["data_profile"].is_object()
            || result["data_profile"]["rows"].as_u64().is_none_or(|value|!(1..=250).contains(&value))
            || result["data_profile"]["columns"].as_array().is_none_or(|items|!(1..=12).contains(&items.len()))
            || result["result"]["model"]!="thinkframe-local"
            || result["result"]["cost_status"]!="local_no_provider_charge"
            || result["result"]["completion_tokens"].as_u64().is_none_or(|value|!(1..=max_output).contains(&value)){
            return Err(UNAVAILABLE.into());
        }
        // This is the authenticated native transport context, not a new server
        // execution receipt, durable job identity or reusable authorization.
        return Ok(json!({"schema":"thinkframe.native-data-response.v1","workspace_id":w,
            "actor_id":actor,"request_id":request_id,"response":result}));
    }
    if resource=="researchContext"{
        let fields=payload.as_object().ok_or(INVALID)?;
        let allowed=["request_id","prompt","agent","tool","doi","max_output_tokens","consent"];
        if fields.len()!=allowed.len() || fields.keys().any(|key|!allowed.contains(&key.as_str()))
            || payload["consent"]!=true{return Err(INVALID.into());}
        let request_id=payload["request_id"].as_str().filter(|value|uuid(value)).ok_or(INVALID)?;
        let prompt=payload["prompt"].as_str().filter(|value|!value.trim().is_empty() && value.len()<=4000).ok_or(INVALID)?;
        let agent=payload["agent"].as_str().filter(|value|matches!(*value,"answer"|"analyze")).ok_or(INVALID)?;
        let tool=payload["tool"].as_str().filter(|value|matches!(*value,"crossref_work"|"datacite_record")).ok_or(INVALID)?;
        let doi=payload["doi"].as_str().ok_or(INVALID)?;
        let (prefix,suffix)=doi.split_once('/').ok_or(INVALID)?;
        let registrant=prefix.strip_prefix("10.").ok_or(INVALID)?;
        if !(4..=9).contains(&registrant.len()) || !registrant.bytes().all(|byte|byte.is_ascii_digit())
            || !(1..=160).contains(&suffix.len()) || !suffix.as_bytes()[0].is_ascii_alphanumeric()
            || !suffix.bytes().all(|byte|byte.is_ascii_alphanumeric() || b"._():;-".contains(&byte)){
            return Err(INVALID.into());
        }
        let max_output=payload["max_output_tokens"].as_u64().filter(|value|(1..=512).contains(value)).ok_or(INVALID)?;
        // Construct the one supported request here. Remote web content cannot
        // invoke this command, select a URL or attach private context/headers.
        let command=json!({"workspace_id":w,"mode":"chat","task":"research",
            "messages":[{"role":"user","content":prompt}],"max_output_tokens":max_output,
            "use_documents":false,"use_memories":false,
            "grant":{"agent":agent,"tool":tool,"doi":doi,"consent":true}});
        let result=read(service.http.post(format!("{}/v1/local/context-chat",service.api))
            .bearer_auth(token).header("X-Request-ID",request_id.replace('-',""))
            .timeout(Duration::from_secs(125)).json(&command),262144).await?;
        if result["documents"].as_array().is_none_or(|items|!items.is_empty())
            || result["memory_ids"].as_array().is_none_or(|items|!items.is_empty())
            || !result["data_profile"].is_null() || result["result"]["model"]!="thinkframe-local"
            || result["result"]["cost_status"]!="local_no_provider_charge"{
            return Err(UNAVAILABLE.into());
        }
        if !result["tool_activity"].is_null(){
            let activity=&result["tool_activity"];
            if activity["agent"]!=agent || activity["tool"]!=tool || activity["data"]["doi"]!=doi
                || activity["invocation_id"].as_str().is_none_or(|value|!uuid(value)){
                return Err(UNAVAILABLE.into());
            }
        }
        // request_id is transport correlation, not an execution/usage receipt.
        return Ok(json!({"workspace_id":w,"actor_id":actor,"request_id":request_id,"response":result}));
    }
    if resource=="geminiConnection"{
        let operation=payload["operation"].as_str().ok_or(INVALID)?;
        let fields=payload.as_object().ok_or(INVALID)?;
        let allowed: &[&str]=match operation{
            "status"=>&["operation"],
            "save"=>&["operation","revision","api_key"],
            "verify"|"disconnect"=>&["operation","revision"],
            _=>return Err(INVALID.into())
        };
        if fields.len()!=allowed.len() || fields.keys().any(|key|!allowed.contains(&key.as_str())){
            return Err(INVALID.into());
        }
        let endpoint=format!("{}/v1/workspaces/{}/gemini-connection",service.api,w);
        let request=if operation=="status"{service.http.get(endpoint)}else{
            let revision=payload["revision"].as_u64().filter(|value|*value<=2147483647).ok_or(INVALID)?;
            if operation=="save"{
                let key=payload["api_key"].as_str().filter(|value|(16..=4096).contains(&value.len())
                    && value.bytes().all(|byte|(33..=126).contains(&byte))).ok_or(INVALID)?;
                service.http.put(endpoint).json(&json!({"revision":revision,"api_key":key}))
            }else if operation=="verify"{
                service.http.post(endpoint).json(&json!({"revision":revision}))
            }else{service.http.delete(endpoint).json(&json!({"revision":revision}))}
        };
        let result=read(request.bearer_auth(token),8192).await?;
        if result["inference_enabled"]!=false || result["revision"].as_u64().is_none_or(|value|value>2147483647)
            || !matches!(result["state"].as_str(),Some("disconnected"|"pending_verification"|"credential_verified"|"verification_expired")){
            return Err(UNAVAILABLE.into());
        }
        return Ok(json!({"workspace_id":w,"actor_id":actor,"connection":result}));
    }
    if resource=="chatCopies" {
        use base64::{Engine,engine::general_purpose::STANDARD};
        let action=payload["action"].as_str().ok_or(INVALID)?;
        let expected:&[&str]=match action {
            "list"=>&["action"],
            "read"=>&["action","id"],
            "delete"=>&["action","id","confirm"],
            "save"=>&["action","id","confirm","ciphertext"],
            _=>return Err(INVALID.into())
        };
        if !audit_fields(&payload,expected) ||
            (action!="list" && !payload["id"].as_str().is_some_and(uuid)) ||
            (matches!(action,"save"|"delete") && payload["confirm"]!=true) {
            return Err(INVALID.into());
        }
        let archive_size=|value:&Value|->Option<usize>{
            let data=value.as_str().filter(|s|s.len()<=1398104)?;
            let bytes=STANDARD.decode(data).ok()?;
            ((80..=1048576).contains(&bytes.len()) &&
                bytes.starts_with(b"ThinkFrame private conversation v1\n")).then_some(bytes.len())
        };
        let size=archive_size(&payload["ciphertext"]);
        if action=="save" && size.is_none(){return Err(INVALID.into());}
        let mut body=payload.clone();
        body["actor_id"]=json!(actor);
        body["workspace_id"]=json!(w);
        let request=service.http.post(format!("{}/v1/chat/copies",service.api)).bearer_auth(token).json(&body);
        let result=read(request,if action=="read"{1408000}else{8192}).await?;
        let entries=result["copies"].as_array().ok_or(UNAVAILABLE)?;
        let mut ids=std::collections::HashSet::new();
        if result["actor_id"]!=actor || result["workspace_id"]!=w || result["action"]!=action ||
            result["id"]!=payload["id"] || !result["enabled"].is_boolean() || entries.len()>20 ||
            !entries.iter().all(|r|r["id"].as_str().is_some_and(|id|uuid(id)&&ids.insert(id)) &&
                r["bytes"].as_u64().is_some_and(|n|(80..=1048576).contains(&n)) && r["created_at"].is_string()) {
            return Err(UNAVAILABLE.into());
        }
        let item=entries.iter().find(|row|row["id"]==payload["id"]).and_then(|v|v["bytes"].as_u64());
        if (action=="delete" && item.is_some()) ||
            (action=="save" && item!=size.map(|v|v as u64)) ||
            (action=="read" && (item.is_none() || item!=archive_size(&result["ciphertext"]).map(|v|v as u64))) ||
            (action!="read" && !result["ciphertext"].is_null()) {return Err(UNAVAILABLE.into());}
        return Ok(result);
    }
    if resource=="personalProviders" {
        if payload.to_string().len()>65536 {return Err(INVALID.into());}
        let action=payload.as_object_mut().ok_or(INVALID)?.remove("action").ok_or(INVALID)?;
        let base=format!("{}/v1/providers",service.api);
        let request=match action.as_str() {
            Some("models") if payload==json!({}) =>
                service.http.get(format!("{}/models?workspace_id={}",base,w)),
            Some("policy"|"usage"|"byok") if payload==json!({}) =>
                service.http.get(format!("{}/{}",base,action.as_str().ok_or(INVALID)?)),
            Some("olderUsage") if audit_fields(&payload,&["before"]) && payload["before"].as_str().is_some_and(uuid) =>
                service.http.post(format!("{}/usage/page",base)).json(&payload),
            Some("save")=>service.http.put(format!("{}/policy",base)).json(&payload),
            Some("key")=>service.http.post(format!("{}/byok",base)).json(&payload),
            Some("revoke")=>{
                let id=payload["id"].as_str().filter(|id|uuid(id)).ok_or(INVALID)?;
                service.http.delete(format!("{}/byok/{}",base,id))
            },
            Some("chat")=>{
                payload["workspace_id"]=json!(w);
                payload["stream"]=json!(false);
                service.http.post(format!("{}/chat",base)).json(&payload).timeout(Duration::from_secs(75))
            },
            _=>return Err(INVALID.into())
        };
        if action=="chat" {
            // Bind both requests before I/O. Independent comparison responses
            // must not block sign-out or release to a replacement session.
            let original=token.to_owned();
            let pending=request.bearer_auth(&original);
            drop(saved);
            let answer=read(pending,524288).await?;
            let latest=state.0.lock().await;
            if !latest.as_ref().is_some_and(|session|session.actor==actor &&
                session.target==service.target() && session.access==original) {
                return Err(INVALID.into());
            }
            return Ok(answer);
        }
        return read(request.bearer_auth(token),524288).await;
    }
    if resource=="members"{
        let endpoint=format!("{}/v1/workspaces/{}/members",service.api,w);
        if payload["action"]!="list"{
            let target=payload["user"].as_str().filter(|s|uuid(s)&&*s!=actor.as_str()).ok_or(INVALID)?;
            let change=match payload["action"].as_str(){
                Some("role")=>service.http.patch(&endpoint).json(&json!({"userId":target,"role":payload["role"]})),
                Some("remove")=>service.http.delete(&endpoint).json(&json!({"userId":target})),
                _=>return Err(INVALID.into())
            };
            let receipt=read(change.bearer_auth(token),8192).await?;
            if payload["action"]=="role"{
                let row=&receipt["member"];
                if row["workspace_id"]!=w||row["user_id"]!=target||row["role"]!=payload["role"]{
                    return Err(UNAVAILABLE.into());
                }
            }else if receipt["ok"]!=true{return Err(UNAVAILABLE.into());}
        }
        return read(service.http.get(endpoint).bearer_auth(token),524288).await;
    }
    let path=match resource.as_str(){
        "local"=>"/v1/local/runs","gemini"=>"/v1/gemini/chats","approvals"=>"/v1/approvals",
        "localRoutes"=>"/v1/local/routes","routes"=>"/v1/intelligence/routes","hostedRoutes"=>"/v1/gemini/routes",
        "objectives"=>"/v1/intelligence/objectives",
        "objectiveModelDispatch"|"objectiveModelPrepare"=>{
            if payload.as_object().is_none_or(|fields|fields.len()!=4)
                || !payload["objective_id"].as_str().is_some_and(uuid)
                || !payload["objective_version"].as_u64().is_some_and(|v|v>0 && v<=9_007_199_254_740_991)
                || payload["confirmed"]!=true
                || !payload["route_token"].as_str().is_some_and(transition_digest){
                return Err(INVALID.into());
            }
            if resource=="objectiveModelPrepare" {"/v1/autonomous/model-prepare"}
            else {"/v1/autonomous/model-dispatch"}
        },
        "objectiveModelTransition"|"objectiveModelCancel"=>{
            let cancelling=resource=="objectiveModelCancel";
            let field_count=if cancelling {3} else {2};
            if payload.as_object().is_none_or(|fields|fields.len()!=field_count)
                || (cancelling && payload["cancel"]!=true)
                || !payload["objective_id"].as_str().is_some_and(uuid)
                || !payload["transition_id"].as_str().is_some_and(transition_digest){
                return Err(INVALID.into());
            }
            "/v1/autonomous/model-transition"
        },
        "modelReleases"|"modelHistory"=>{
            if payload.as_object().is_none_or(|fields|fields.len()!=1)
                || !payload["id"].as_str().is_some_and(uuid){return Err(INVALID.into());}
            if resource=="modelHistory" {"/v1/autonomous/model-history"} else {"/v1/autonomous/model-releases"}
        },
        "workerAvailability"=>{
            if payload.as_object().is_none_or(|fields| !fields.is_empty()){return Err(INVALID.into());}
            "/v1/aai/availability"
        },
        "deliverables"=>{
            if payload.as_object().is_none_or(|fields|fields.len()!=2)
                || !payload["objective_id"].as_str().is_some_and(uuid)
                || !payload["version"].as_u64().is_some_and(|v|v>0 && v<=9_007_199_254_740_991){
                return Err(INVALID.into());
            }
            "/v1/aai/deliverables"
        },
        "objectiveModelFit"=>{
            if payload.as_object().is_none_or(|fields|fields.len()!=1)
                || !payload["objective_id"].as_str().is_some_and(uuid){return Err(INVALID.into());}
            "/v1/autonomous/model-route"
        },
        "knowledge"=>"/v1/knowledge","workflow"=>"/v1/workflows","schedules"=>"/v1/workflow-schedules",
        "github"=>"/v1/github-profile","orcid"=>"/v1/orcid-profile",
        "library"=>"/v1/library","connectors"=>"/v1/connectors","training"=>"/v1/training","knowledgeLifecycle"=>"/v1/knowledge-lifecycle","capacity"=>"/v1/execution-policy","billing"=>"/v1/billing","entitlements"=>"/v1/entitlements",
        _=>return Err("Unknown service".into())
    };
    if matches!(resource.as_str(),"github"|"orcid") && !matches!(payload["operation"].as_str(),
        Some("status"|"repositories"|"works"|"sync"|"enable_sync"|"disable_sync"|"disconnect")){
        return Err("Use the workspace identity flow".into());
    }

    payload.as_object_mut().ok_or(UNAVAILABLE)?.insert("workspace_id".into(),json!(w));
    let body_limit=if resource=="workflow" && payload["operation"]=="caption_revisions" && payload["action"]=="append" {1048576} else {65536};
    if payload.to_string().len()>body_limit{return Err("Request too large".into());}
    let graph_review=matches!(resource.as_str(),"localRoutes"|"routes")
        && payload["graph_node"].as_str().is_some()
        && matches!(payload["operation"].as_str(),Some("preview"|"submit"));
    let local_documents=resource=="local" && payload["operation"]=="submit"
        && payload["use_documents"]==true;
    let vector_search=resource=="knowledge" && payload["operation"]=="search"
        && (payload["method"]=="vector" || payload["method"]=="hybrid");
    let objective_search=resource=="objectives" && payload["operation"]=="source_options"
        && payload["discovery"]["confirmed"]==true
        && matches!(payload["discovery"]["method"].as_str(),Some("vector"|"hybrid"));
    let hosted_context=resource=="gemini"
        && matches!(payload["operation"].as_str(),Some("context_preview"|"context_submit"))
        && (payload["method"]=="vector" || payload["method"]=="hybrid")
        && payload["document_query"].as_str().is_some_and(|query|!query.trim().is_empty());
    let mut request=service.http.post(format!("{}{}",service.api,path)).bearer_auth(token).json(&payload);
    // Only operations awaiting bounded semantic retrieval extend the ordinary
    // transport deadline. Keep the same session and never replay a timed-out POST.
    if local_documents {request=request.timeout(Duration::from_secs(100));}
    else if vector_search || objective_search || hosted_context {request=request.timeout(Duration::from_secs(80));}
    else if graph_review {request=request.timeout(Duration::from_secs(50));}
    if resource=="objectiveModelFit" {
        return read(request.timeout(Duration::from_secs(25)),4096).await;
    }
    if resource=="objectiveModelPrepare" {
        let receipt=read(request.timeout(Duration::from_secs(25)),4096).await?;
        if receipt["state"]!="requested" ||
            !receipt["transition_id"].as_str().is_some_and(transition_digest){
            return Err(UNAVAILABLE.into());
        }
        return Ok(json!({"state":"requested","transition_id":receipt["transition_id"]}));
    }
    if resource=="objectiveModelCancel" {
        let receipt=read(request.timeout(Duration::from_secs(25)),4096).await?;
        if !matches!(receipt["state"].as_str(),Some("cancellation_requested"|"superseded")){
            return Err(UNAVAILABLE.into());
        }
        return Ok(json!({"state":receipt["state"]}));
    }
    if resource=="objectiveModelTransition" {
        let receipt=read(request.timeout(Duration::from_secs(25)),4096).await?;
        if !matches!(receipt["state"].as_str(),
            Some("requested"|"draining"|"loading"|"ready"|"failed"|"restored"|"superseded")){
            return Err(UNAVAILABLE.into());
        }
        return Ok(json!({"state":receipt["state"]}));
    }
    let response=request.send().await.map_err(|_|UNAVAILABLE)?;
    if resource=="objectives" && response.status().as_u16()==409
        && matches!(payload["operation"].as_str(),Some("queue_tools"|"tool_permission"|"stop_tools"|"save_remaining"|"publish_tool_result"|"save_tool_result")) {
        return Err("OBJECTIVE_REVIEW_CONFLICT".into());
    }
    let result=read_response(response,2097152).await?;
    let scoped=|v:&Value|v.get("workspace_id").is_none_or(|id|id==&w)
        && v.get("actor_id").is_none_or(|id|id==&actor);
    if (resource=="gemini" && !crate::receipt::hosted(&result,&w,&actor))
        || !scoped(&result) || result.as_array().is_some_and(|items|!items.iter().all(scoped)){
        return Err(UNAVAILABLE.into());
    }
    Ok(result)
}

#[tauri::command]
pub(crate) fn desktop_notify(window:WebviewWindow)->Result<(),String>{
    super::local_launcher(&window)?;
    if !window.is_focused().unwrap_or(true) {
        window.request_user_attention(Some(tauri::UserAttentionType::Informational))
            .map_err(|_|"Notification unavailable")?;
    }
    Ok(())
}

#[tauri::command]
pub(crate) async fn desktop_stream(window:WebviewWindow,state:State<'_,DesktopSession>,
    actor:String,workspace:String,resource:String,id:String,events:tauri::ipc::Channel<Value>)->Result<bool,String>{
    super::local_launcher(&window)?;
    if !uuid(&id)||!uuid(&workspace){return Err(INVALID.into());}
    let (path,kind)=match resource.as_str(){
        "local"=>("local/runs","local_chat"),
        "gemini"=>("gemini/chats","gemini_chat"),
        _=>return Err(UNAVAILABLE.into())
    };
    let service=Service::new()?;
    let session=state.0.lock().await;
    let user=session.as_ref().ok_or(INVALID)?;
    if user.actor!=actor || user.target!=service.target() || user.expires<=Instant::now(){return Err(INVALID.into());}
    let request=service.http.get(format!("{}/v1/{}/{}/events?workspace_id={}",service.api,path,id,workspace))
        .bearer_auth(&user.access).header("accept","text/event-stream");
    let generation=state.1.fetch_add(1,Ordering::SeqCst)+1;
    drop(session);
    let mut response=request.send().await.map_err(|_|UNAVAILABLE)?;
    if response.status()!=200 || response.headers().get("content-type").and_then(|h|h.to_str().ok())
        .and_then(|s|s.split(';').next())!=Some("text/event-stream"){return Err(UNAVAILABLE.into());}
    let mut total=0usize;
    let mut frames=0usize;
    let mut seen=false;
    let mut pending=Vec::new();
    while let Some(chunk)=response.chunk().await.map_err(|_|UNAVAILABLE)?{
        total+=chunk.len();
        if total>4194304{return Err(UNAVAILABLE.into());}
        for &byte in chunk.iter(){
            pending.push(byte);
            if pending.len()>262144{return Err(UNAVAILABLE.into());}
            if !pending.ends_with(b"\n\n"){continue;}
            if state.1.load(Ordering::SeqCst)!=generation{return Ok(false);}
            frames+=1;
            if frames>64{return Err(UNAVAILABLE.into());}
            let frame=std::mem::take(&mut pending);
            if frame==b": heartbeat\n\n"{continue;}
            if frame==b"event: reconnect\ndata: {}\n\n"{return seen.then_some(true).ok_or_else(||UNAVAILABLE.into());}
            let data=frame.strip_prefix(b"data: ").ok_or(UNAVAILABLE)?;
            let run:Value=crate::receipt::decode(data).map_err(|_|UNAVAILABLE)?;
            if run["id"]!=id || run["workspace_id"]!=workspace || run["actor_id"]!=actor || run["kind"]!=kind
                || !crate::receipt::valid_state(&run)
                || (kind=="gemini_chat" && !crate::receipt::hosted(&run,&workspace,&actor)){
                return Err(UNAVAILABLE.into());
            }
            let terminal=!matches!(run["state"].as_str(),Some("queued"|"running"))
                && run["answer_state"]!="accounting_pending";
            events.send(run).map_err(|_|UNAVAILABLE)?;
            seen=true;
            if terminal{return Ok(false);}
        }
    }
    if !seen || !pending.is_empty(){return Err(UNAVAILABLE.into());}
    Ok(true)
}
