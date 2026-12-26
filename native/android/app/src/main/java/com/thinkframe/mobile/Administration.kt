package com.thinkframe.mobile

import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.text.selection.SelectionContainer
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.unit.dp
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.launch
import org.json.JSONObject

private fun ceiling(text:String,maximum:Int):Any{
    if(text.isEmpty())return JSONObject.NULL
    val n=text.toInt()
    require(n in 0..maximum && n.toString()==text)
    return n
}

@Composable
fun Administration(api:NativeApi,workspace:String,back:()->Unit){
    val scope=rememberCoroutineScope()
    var actor by remember(workspace){mutableStateOf<String?>(null)}
    var panel by remember{mutableStateOf("Daily")}
    var busy by remember{mutableStateOf(false)}
    var menu by remember{mutableStateOf(false)}
    var notice by remember{mutableStateOf("")}
    var revision by remember{mutableStateOf<Int?>(null)}
    var report by remember{mutableStateOf("")}
    var rows by remember{mutableStateOf(emptyList<String>())}
    var first by remember{mutableStateOf("")}
    var second by remember{mutableStateOf("")}
    var enabled by remember{mutableStateOf(false)}
    var confirm by remember{mutableStateOf(false)}
    var expanded by remember{mutableStateOf(false)}
    var rules by remember{mutableStateOf(emptySet<Rule>())}
    var statements by remember{mutableStateOf<JSONObject?>(null)}
    fun clear(){
        rules=emptySet();statements=null
        notice="";revision=null;report="";rows=emptyList();first="";second="";enabled=false;expanded=false
    }
    fun send(edit:Boolean,record:JSONObject?=null){
        if(busy)return
        busy=true
        scope.launch{
            try{
                val user=api.approvalIdentity()
                require(actor==null||actor==user)
                actor=user
                val cmd=record?:JSONObject()
                if(panel=="Capacity")cmd.put("timeline",true)
                if(panel=="Roles"||panel=="Capacity")cmd.put("scope",panel.lowercase())
                if(edit){
                    cmd.put("revision",checkNotNull(revision))
                    when(panel){
                        "Daily"->cmd.put("daily_jobs",ceiling(first,100000))
                        "Capacity"->cmd.put("monthly",ceiling(first,3100000)).put("member_daily",ceiling(second,100000))
                        "Statements"->{if(record==null)cmd.put("enabled",!enabled)}
                        "Roles"->cmd.put("restrictions",encodeRules(rules))
                        else->error("Invalid panel")
                    }
                }
                val data=JSONObject(api.templateCommand(workspace,user,if(panel=="Statements")"statements" else "limits",cmd))
                val version=data.getInt("revision")
                require(data.getString("workspace_id")==workspace&&version>=0&&(!edit||version==checkNotNull(revision)+(if(record==null)1 else 0)))
                require(api.approvalIdentity()==user)
                clear()
                if(data.getBoolean("can_edit"))revision=version
                fun number(name:String)=if(data.isNull(name))"" else data.getInt(name).toString()
                fun values(name:String):List<JSONObject>{
                    val list=data.getJSONArray(name)
                    require(list.length()<=500)
                    return List(list.length()){list.getJSONObject(it)}
                }
                rows=when(panel){
                    "Daily"->{
                        first=number("daily_jobs")
                        listOf("Today · "+data.getInt("admissions")+" / "+first.ifEmpty{"no ceiling"})+
                            values("activity").map{it.getString("kind")+" · "+it.getInt("succeeded")+" succeeded · "+
                                it.getInt("failed")+" failed · "+it.getInt("active")+" active"}
                    }
                    "Capacity"->{
                        first=number("monthly");second=number("member_daily")
                        val counts=data.getJSONArray("daily_counts")
                        require(counts.length() in 1..31)
                        fun quota(key:String)=if(data.isNull(key))"uncapped" else data.getLong(key).toString()
                        listOf("Month admissions · "+data.getLong("month_admitted"),"Peak member · "+data.getLong("peak_member"),
                            "Capacity · "+data.getString("status").replace('_',' '),
                            "Remaining today · "+quota("remaining_today")+" · This month · "+quota("remaining_month"),
                            "Even daily share through month end · "+quota("even_daily_share"),
                            "Workspace ceilings warn at 90%. Member, role and provider limits still apply.")+
                            (0 until counts.length()).reversed().take(7).map{i->"Day "+(i+1)+" UTC · "+counts.getLong(i)+" admissions"}+
                            listOf("Retained leases started this UTC month · reserved time only")+
                            values("compute").map{it.getString("workload")+" · "+it.getString("device_class")+" · "+
                                it.getLong("attempts")+" attempts · "+it.getLong("active")+" active · "+
                                it.getLong("succeeded")+" succeeded · "+it.getLong("interrupted")+" interrupted · "+
                                it.getLong("lease_ms")+" ms reserved"}+
                            values("roles").map{it.getString("role")+" · "+it.getLong("calls")+" calls · "+it.getLong("outputs")+" output tokens"}
                    }
                    "Roles"->{
                        rules=restrictions(values("restrictions"))
                        rules.map{it.role+" cannot queue "+it.kind}.ifEmpty{listOf("No extra role restrictions.")}
                    }
                    else->{
                        enabled=data.getBoolean("enabled")
                        require(data.getJSONArray("documents").length()<=120)
                        statements=data
                        listOf(if(enabled)"Free reporting active" else "Free reporting off")+
                            values("statements").map{
                                require(it.getString("cost_status")=="zero_verified")
                                it.getString("month")+" · "+it.getInt("receipts")+" receipts · "+it.getString("total_tokens")+" tokens"
                            }+values("quotes").map{
                                require(it.getString("workspace_id")==workspace&&it.getLong("amount_due_minor")==0L)
                                it.getString("plan_name")+" · "+it.getInt("seats")+" seats · nothing due"
                            }
                    }
                }
                report=data.toString(2)
                if(edit)notice="Workspace changes saved."
            }catch(e:CancellationException){throw e}
            catch(_:Exception){clear();notice="Report or change unconfirmed. Reload to check access, ceilings and revision."}
            finally{busy=false}
        }
    }
    if(confirm)AlertDialog(onDismissRequest={confirm=false},title={Text("Apply changes to this workspace?")},
        confirmButton={TextButton({confirm=false;send(true)}){Text("Confirm")}},dismissButton={TextButton({confirm=false}){Text("Cancel")}})
    LazyColumn(verticalArrangement=Arrangement.spacedBy(8.dp)){
        item{TeamAdmin(api,workspace)}
        item{BillingPanel(api,workspace)}
        item{
            TextButton(back,enabled=!busy){Text("Back")}
            Box{
                OutlinedButton({menu=true},enabled=!busy){Text(panel)}
                DropdownMenu(menu,{menu=false}){
                    listOf("Daily","Capacity","Roles","Statements").forEach{ choice->
                        DropdownMenuItem(text={Text(choice)},onClick={clear();panel=choice;menu=false})
                    }
                }
            }
            Button({send(false)},enabled=!busy){Text("Load report")}
            if(busy)LinearProgressIndicator()
            if(notice.isNotEmpty())Text(notice)
        }
        items(rows){Text(it)}
        item{
            if(revision!=null){
                if(panel=="Statements"){
                    Text("Reporting uses verified free usage. This control grants no paid access.")
                    statements?.let{data->key(data){StatementTools(data,!busy){send(true,it)}}}
                }else if(panel=="Roles")JobRestrictions(rules,!busy){rules=it}
                else {
                    Text("Blank removes a ceiling. Zero blocks new durable jobs. Existing jobs keep their state.")
                    OutlinedTextField(first,{first=it},enabled=!busy,label={Text(if(panel=="Daily")"Jobs per day" else "Jobs per month")})
                    if(panel=="Capacity")OutlinedTextField(second,{second=it},enabled=!busy,label={Text("Jobs per member per day")})
                }
                Button({confirm=true},enabled=!busy){
                    Text(if(panel=="Statements"){if(enabled)"Disable free reporting" else "Enable free reporting"}else if(panel=="Roles")"Save restrictions" else "Save limits")
                }
            }
            if(report.isNotBlank()){
                TextButton({expanded=!expanded}){Text("Full report and change history")}
                if(expanded)SelectionContainer{Text(report)}
            }
        }
    }
}

data class TeamMember(val id:String,val role:String,val status:String)

@Composable
private fun TeamAdmin(api:NativeApi,workspace:String){
    val scope=rememberCoroutineScope()
    var rows by remember(workspace){mutableStateOf(emptyList<TeamMember>())}
    var actor by remember(workspace){mutableStateOf<String?>(null)}
    var busy by remember(workspace){mutableStateOf(false)}
    var notice by remember(workspace){mutableStateOf("")}
    var selected by remember(workspace){mutableStateOf<String?>(null)}
    var change by remember(workspace){mutableStateOf("")}
    var offset by remember(workspace){mutableStateOf(0)}
    fun load(target:String?=null,role:String?=null){
        if(busy)return
        selected=null;busy=true
        scope.launch{
            try{
                val user=api.approvalIdentity()
                require(target==null || user==actor)
                rows=api.team(workspace,user,target,role)
                actor=user;offset=0;notice="Current membership"
            }catch(e:CancellationException){throw e}
            catch(_:Exception){rows=emptyList();notice="Membership unavailable. Reload before repeating changes."}
            finally{busy=false}
        }
    }
    Column {
        Button({load()},enabled=!busy){Text("Refresh team membership")}
        Text(notice)
        if(offset>0)TextButton({selected=null;offset-=10},enabled=!busy){Text("Previous members")}
        rows.drop(offset).take(10).forEach{member->
            SelectionContainer{Text(member.id+" · "+member.role+" · "+member.status)}
            if(member.id!=actor&&member.role!="owner"){
                TextButton({selected=member.id;change=""},enabled=!busy){Text("Manage access")}
                if(selected==member.id){
                    listOf("admin","manager","member","viewer","remove").filter{it!=member.role}.forEach{value->
                        FilterChip(selected=change==value,onClick={change=value},label={Text(value)},enabled=!busy)
                    }
                    Button({load(member.id,change.takeUnless{it=="remove"})},enabled=!busy&&change.isNotEmpty()){
                        Text(if(change=="remove")"Confirm removal" else "Confirm role change")
                    }
                    TextButton({selected=null},enabled=!busy){Text("Cancel")}
                }
            }
        }
        if(offset+10<rows.size)TextButton({selected=null;offset+=10},enabled=!busy){Text("Next members")}
    }
}
