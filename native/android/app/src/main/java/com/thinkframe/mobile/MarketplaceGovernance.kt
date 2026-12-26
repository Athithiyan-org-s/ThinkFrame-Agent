package com.thinkframe.mobile

import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.text.selection.SelectionContainer
import androidx.compose.material3.*
import androidx.compose.runtime.*
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Job
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.launch
import org.json.JSONArray
import org.json.JSONObject
import java.time.OffsetDateTime
import java.time.ZoneOffset
import java.util.UUID

private data class MarketplaceDecision(val command:JSONObject,val actor:String,val detail:JSONObject)
private fun governanceRows(array:JSONArray,max:Int):List<JSONObject>{require(array.length()<=max);return List(array.length()){array.getJSONObject(it)}}
private fun governanceBound(data:JSONObject,workspace:String,actor:String,kind:String,command:JSONObject):JSONObject {
    require(data.getString("workspace_id")==workspace && data.getString("actor_id")==actor && data.getString("kind")==kind && data.get("execution_authorized")==false)
    val admin=data.getBoolean("can_admin")
    governanceRows(data.getJSONArray("entries"),30).forEach{row->
        val publisher=row.getString("publisher");val identity=row.getString("source_id");val listing=row.getJSONObject("listing");val manifest=row.getJSONObject("manifest")
        UUID.fromString(publisher);UUID.fromString(identity)
        require(row.getBoolean("own")==(publisher==actor) && row.getBoolean("can_manage")==row.getBoolean("own") && (!row.getBoolean("can_moderate") || admin) &&
            row.getInt("source_revision") in 1..100 && row.getString("fingerprint").matches(Regex("[a-f0-9]{64}")) &&
            listing.getString("publisher")==publisher && listing.getString("source_id")==identity && listing.getInt("revision")>=0 &&
            listing.getInt("source_revision") in 1..100 && listing.getString("fingerprint").matches(Regex("[a-f0-9]{64}")) &&
            manifest.getString("kind")==kind && manifest.get("execution_authorized")==false &&
            (!command.has("source_id") || (identity==command.getString("source_id") && publisher==command.getString("publisher"))))
        listing.getBoolean("blocked");manifest.getBoolean("supported")
    }
    governanceRows(data.getJSONArray("groups"),100).forEach{group->
        UUID.fromString(group.getString("id"));val members=group.getJSONArray("members")
        require(group.getInt("revision")>0 && group.getString("members_digest").matches(Regex("[a-f0-9]{64}")) && members.length()<=25 &&
            (0 until members.length()).any{members.getString(it)==actor})
    }
    governanceRows(data.getJSONArray("recipients"),100).forEach{UUID.fromString(it.getString("id"));it.getJSONArray("groups")}
    governanceRows(data.getJSONArray("history"),50).forEach{event->
        require((admin || event.getString("publisher")==actor) && (!command.has("source_id") ||
            event.getString("source_id")==command.getString("source_id") && event.getString("publisher")==command.getString("publisher")))
    }
    data.getBoolean("history_complete");data.getBoolean("recipients_complete")
    command.optJSONObject("change")?.let{change->
        val receipt=data.getJSONObject("receipt")
        require(data.getString("command_id")==change.getString("id") && data.get("reused") is Boolean &&
            listOf("id","action","publisher","source_id","fingerprint").all{receipt.getString(it)==change.getString(it)} &&
            receipt.getInt("source_revision")==change.getInt("source_revision") && receipt.getInt("listing_revision")==change.getInt("listing_revision")+1)
    }
    return data
}

@Composable
fun MarketplaceGovernance(api:NativeApi,workspace:String,kind:String){
    val scope=rememberCoroutineScope()
    val owner=remember(api,workspace,kind){Any()}
    val currentOwner by rememberUpdatedState(owner)
    var job by remember(owner){mutableStateOf<Job?>(null)}
    DisposableEffect(owner){onDispose{job?.cancel()}}
    var expanded by remember(owner){mutableStateOf(false)}
    var busy by remember(owner){mutableStateOf(false)}
    var actor by remember(owner){mutableStateOf<String?>(null)}
    var view by remember(owner){mutableStateOf<JSONObject?>(null)}
    var page by remember(owner){mutableStateOf<JSONObject?>(null)}
    var query by remember(owner){mutableStateOf("")}
    var notice by remember(owner){mutableStateOf("")}
    var draft by remember(owner){mutableStateOf<JSONObject?>(null)}
    var action by remember(owner){mutableStateOf("share_users")}
    var reason by remember(owner){mutableStateOf("")}
    var recipients by remember(owner){mutableStateOf(emptySet<String>())}
    var groupID by remember(owner){mutableStateOf("")}
    var expiry by remember(owner){mutableStateOf("")}
    var pending by remember(owner){mutableStateOf<MarketplaceDecision?>(null)}
    var confirmed by remember(owner){mutableStateOf(false)}
    var historyShown by remember(owner){mutableStateOf(false)}
    fun discard(){pending=null;confirmed=false}
    fun browse(start:Int=0)=JSONObject().put("operation","marketplace_governance").put("kind",kind).put("action","list").put("query",query).put("offset",start)
    fun request(command:JSONObject,apply:(String,String)->Unit){
        if(busy)return
        busy=true
        job=scope.launch{
            try{
                val user=api.approvalIdentity()
                currentCoroutineContext().ensureActive();if(currentOwner!==owner)return@launch
                require(actor==null || actor==user)
                val raw=api.templateCommand(workspace,user,"library",command)
                currentCoroutineContext().ensureActive();if(currentOwner!==owner)return@launch
                require(api.approvalIdentity()==user)
                currentCoroutineContext().ensureActive();if(currentOwner!==owner)return@launch
                apply(raw,user);actor=user
            }catch(e:CancellationException){throw e}
            catch(_:Exception){if(currentOwner===owner){view=null;draft=null;discard();notice="Listing or decision unconfirmed. Read current governance history before another decision; no retry was sent."}}
            finally{if(currentOwner===owner){busy=false;job=null}}
        }
    }
    fun load(command:JSONObject){
        request(command){raw,user->
            view=governanceBound(JSONObject(raw),workspace,user,kind,command)
            page=JSONObject(command.toString()).also{it.remove("change")};draft=null;discard()
            notice=if(command.has("change"))"Exact command receipt confirmed. Current listing refreshed; existing installations retain their private versions." else "Current author and administrator scope loaded."
        }
    }
    fun select(entry:JSONObject,operation:String){draft=JSONObject(entry.toString());action=operation;reason="";recipients=emptySet();groupID="";expiry="";discard()}
    fun prepare(){
        val entry=draft?:return;val current=view?:return;val user=actor?:return
        if(busy)return
        try{
            require(reason.trim().length in 1..200)
            val listing=entry.getJSONObject("listing")
            val target=if(action in listOf("restrict","restore"))listing else entry
            val change=JSONObject().put("id",UUID.randomUUID().toString()).put("action",action).put("publisher",entry.getString("publisher"))
                .put("source_id",entry.getString("source_id")).put("source_revision",target.getInt("source_revision")).put("fingerprint",target.getString("fingerprint"))
                .put("listing_revision",listing.getInt("revision")).put("consent",true).put("reason",reason.trim())
            if(action in listOf("publish","share_users","share_group")){
                val group=governanceRows(current.getJSONArray("groups"),100).firstOrNull{it.getString("id")==groupID}
                require(action!="share_users" || recipients.size in 1..25);require(action!="share_group" || group!=null)
                change.put("recipients",JSONArray(if(action=="share_users")recipients.sorted() else emptyList<String>()))
                    .put("group_id",if(action=="share_group")group!!.getString("id") else JSONObject.NULL)
                    .put("group_revision",if(action=="share_group")group!!.getInt("revision") else JSONObject.NULL)
                    .put("members_digest",if(action=="share_group")group!!.getString("members_digest") else JSONObject.NULL)
                    .put("expires_at",if(action=="publish")JSONObject.NULL else OffsetDateTime.parse(expiry).withOffsetSameInstant(ZoneOffset.UTC).toString())
            }
            val command=browse().put("change",change)
            val details=JSONObject().put("actor_id",user).put("workspace_id",workspace).put("command",command)
                .put("manifest",entry.getJSONObject("manifest")).put("current_listing",listing)
            discard()
            if(action in listOf("restrict","restore")){pending=MarketplaceDecision(command,user,details);return}
            request(JSONObject().put("operation","history").put("kind",kind).put("id",entry.getString("source_id")).put("offset",0)){raw,confirmedActor->
                require(confirmedActor==user)
                val rows=governanceRows(JSONArray(raw),30)
                require(rows.isNotEmpty() && rows[0].getInt("revision")==entry.getInt("source_revision") && rows.all{
                    it.getString("workspace_id")==workspace && it.getString("actor_id")==user && it.getString("kind")==kind && it.getString("id")==entry.getString("source_id")})
                details.put("source",rows[0]);pending=MarketplaceDecision(command,user,details)
                notice="Exact current owned definition loaded. Review its full contents and audience."
            }
        }catch(_:Exception){notice="Choose the displayed audience, a complete ISO UTC private expiry and a reason of 1–200 characters."}
    }
    TextButton({expanded=!expanded},enabled=!busy){Text("Publication, private sharing and governance")}
    if(expanded)Column{
        Text("Authors publish or privately share their latest definitions. Administrators can restrict listings; restoration leaves them withdrawn. No credentials, private context access or execution grants transfer.")
        OutlinedTextField(query,{if(it.length<=80){query=it;view=null;draft=null;discard()}},enabled=!busy,label={Text("Title or project")})
        Button({load(browse())},enabled=!busy){Text("Read current records")}
        Text(notice)
        view?.let{result->
            val entries=governanceRows(result.getJSONArray("entries"),30)
            Text("Actor "+result.getString("actor_id")+" · Workspace "+workspace)
            Text(if(result.getBoolean("can_admin"))"Administrator controls available" else "Author controls only")
            if(entries.isEmpty())Text("No matching retained definitions")
            entries.forEach{entry->
                val listing=entry.getJSONObject("listing")
                Text(entry.getString("project")+" / "+entry.getString("title")+" · source v"+entry.getInt("source_revision")+" · "+listing.getString("status"))
                SelectionContainer{Text(entry.toString(2))}
                if(entry.getBoolean("can_manage")){
                    if(!listing.getBoolean("blocked") && entry.getJSONObject("manifest").getBoolean("supported")){
                        if(result.getBoolean("can_admin"))TextButton({select(entry,"publish")},enabled=!busy){Text("Review workspace publication")}
                        TextButton({select(entry,"share_users")},enabled=!busy){Text("Review selected recipients")}
                        if(result.getJSONArray("groups").length()>0)TextButton({select(entry,"share_group")},enabled=!busy){Text("Review private project group")}
                    }
                    TextButton({select(entry,"withdraw")},enabled=!busy){Text("Review withdrawal")}
                }
                if(entry.getBoolean("can_moderate"))TextButton({select(entry,if(listing.getBoolean("blocked"))"restore" else "restrict")},enabled=!busy){Text(if(listing.getBoolean("blocked"))"Review restoration" else "Review restriction")}
                TextButton({load(browse().put("action","history").put("query","").put("publisher",entry.getString("publisher")).put("source_id",entry.getString("source_id")))},enabled=!busy){Text("Read immutable governance history")}
            }
            page?.let{current->
                val history=current.getString("action")=="history";val step=if(history)50 else 30;val offset=current.getInt("offset")
                if(offset>0)TextButton({load(JSONObject(current.toString()).put("offset",maxOf(0,offset-step)))},enabled=!busy){Text("Previous records")}
                if(offset+step<=30000 && (if(history)!result.getBoolean("history_complete") else entries.size==30 || !result.getBoolean("recipients_complete")))
                    TextButton({load(JSONObject(current.toString()).put("offset",offset+step))},enabled=!busy){Text("Next records and authorized contacts")}
            }
            TextButton({historyShown=!historyShown}){Text("Governance history")}
            if(historyShown)SelectionContainer{Text(result.getJSONArray("history").toString(2))}
        }
        draft?.let{entry->view?.let{result->
            val groups=governanceRows(result.getJSONArray("groups"),100)
            Text("Prepare "+action+" · "+entry.getString("title"))
            OutlinedTextField(reason,{if(it.length<=200){reason=it;discard()}},enabled=!busy,label={Text("Reason, 1–200 characters")})
            if(action=="share_users"){
                Text("Select 1–25 authorized contacts. IDs and existing shared project names are shown. This contact page is bounded.")
                governanceRows(result.getJSONArray("recipients"),100).forEach{person->
                    val id=person.getString("id");val ids=person.getJSONArray("groups")
                    val names=(0 until ids.length()).joinToString(", "){index->val identity=ids.getString(index);groups.firstOrNull{it.getString("id")==identity}?.getString("name")?:identity}
                    Text(id+" · "+names.ifEmpty{"workspace contact"})
                    Checkbox(id in recipients,{checked->recipients=if(checked)recipients+id else recipients-id;discard()},enabled=!busy && (recipients.size<25 || id in recipients))
                }
            }
            if(action=="share_group"){
                Text("Existing private project group")
                groups.forEach{group->TextButton({groupID=group.getString("id");discard()},enabled=!busy){Text((if(groupID==group.getString("id"))"Selected · " else "")+group.getString("name")+" · v"+group.getInt("revision"))}}
                groups.firstOrNull{it.getString("id")==groupID}?.let{SelectionContainer{Text(it.toString(2))}}
            }
            if(action in listOf("share_users","share_group"))OutlinedTextField(expiry,{expiry=it;discard()},enabled=!busy,label={Text("Expiry in ISO UTC, within 30 days")})
            Button({prepare()},enabled=!busy && reason.isNotBlank()){Text("Prepare exact decision")}
        }}
        pending?.let{decision->
            Text("Exact governance decision. Private group membership changes require renewed sharing. Withdrawal retains installed copies; restoration does not republish a listing.")
            SelectionContainer{Text(decision.detail.toString(2))}
            Text("I confirm this exact source, fingerprint, listing revision, audience, expiry and reason")
            Checkbox(confirmed,{confirmed=it},enabled=!busy)
            Button({if(confirmed && actor==decision.actor){confirmed=false;load(decision.command)}},enabled=!busy && confirmed){Text("Submit confirmed decision")}
            TextButton({discard()},enabled=!busy){Text("Discard review")}
        }
    }
}
