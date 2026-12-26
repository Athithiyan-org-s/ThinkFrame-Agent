package com.thinkframe.mobile

import androidx.compose.foundation.layout.Row
import androidx.compose.material3.*
import androidx.compose.runtime.*
import java.util.UUID
import org.json.JSONArray
import org.json.JSONObject

private val roles=listOf("admin","manager","member")
private val kinds=listOf("chat_response","comparison","agent_run","knowledge_ingest","team_run",
    "workflow_run","local_chat","gemini_chat","local_speech","neural_media","model_training")
internal data class Rule(val role:String,val kind:String)

internal fun restrictions(rows:List<JSONObject>):Set<Rule>{
    val rules=rows.map{Rule(it.getString("role"),it.getString("kind"))}.toSet()
    require(rules.size==rows.size && rules.all{it.role in roles && it.kind in kinds})
    return rules
}

internal fun encodeRules(rules:Set<Rule>)=JSONArray().apply{
    for(role in roles)for(kind in kinds)if(Rule(role,kind) in rules)
        put(JSONObject().put("role",role).put("kind",kind))
}

@Composable
internal fun JobRestrictions(rules:Set<Rule>,enabled:Boolean,update:(Set<Rule>)->Unit){
    var selected by remember{mutableStateOf("member")}
    Text("Checked jobs are blocked for new requests. Clearing a restriction keeps all other authorizations in place.")
    Row{
        roles.forEach{role->TextButton({selected=role},enabled=enabled&&selected!=role){Text(role)}}
    }
    for(kind in kinds){
        val rule=Rule(selected,kind)
        Row{
            Checkbox(rule in rules,{block->update(if(block)rules+rule else rules-rule)},enabled=enabled)
            Text("Block "+kind.replace('_',' ')+" for "+selected)
        }
    }
}

private fun JSONObject.records(key:String):List<JSONObject>{
    val rows=getJSONArray(key)
    require(rows.length()<=500)
    return List(rows.length()){rows.getJSONObject(it)}
}

@Composable
internal fun StatementTools(data:JSONObject,ready:Boolean,send:(JSONObject)->Unit){
    var expanded by remember{mutableStateOf(false)}
    var name by remember{mutableStateOf("")}
    var seats by remember{mutableStateOf("")}
    var unit by remember{mutableStateOf("")}
    var currency by remember{mutableStateOf("USD")}
    var pending by remember{mutableStateOf<Pair<String,JSONObject>?>(null)}
    TextButton({expanded=!expanded},enabled=ready){Text("Closed months and internal estimates")}
    if(!expanded)return
    Text("All amounts use minor currency units. Estimates create no charge or entitlement.")
    val docs=data.records("documents")
    val quotes=data.records("quotes")
    val enabled=data.getBoolean("enabled")
    if(enabled){
        data.records("statements").forEach{statement->
            val month=statement.getString("month")
            if(month<data.getString("current_month") && docs.none{it.getString("month")==month}){
                TextButton({pending="Save an immutable statement for "+month+"?" to JSONObject().put("issue_month",month)},
                    enabled=ready){Text("Issue statement for "+month)}
            }
        }
        if(docs.isNotEmpty()){
            OutlinedTextField(name,{if(it.length<=80)name=it},label={Text("Plan name")},enabled=ready,singleLine=true)
            OutlinedTextField(seats,{if(it.length<=6)seats=it},label={Text("Seats")},enabled=ready)
            OutlinedTextField(unit,{if(it.length<=9)unit=it},label={Text("Monthly price per seat in minor units")},enabled=ready)
            Row{
                listOf("USD","EUR","GBP","INR").forEach{code->
                    TextButton({currency=code},enabled=ready&&code!=currency){Text(code)}
                }
            }
        }
    }
    val count=seats.toIntOrNull()?:0
    val price=unit.toIntOrNull()?:-1
    val valid=name.isNotBlank()&&count in 1..100000&&price in 0..100000000&&
        count.toString()==seats&&price.toString()==unit
    docs.forEach{doc->
        val month=doc.getString("month")
        val id=doc.getString("id")
        val quote=quotes.firstOrNull{it.getString("statement_id")==id && it.isNull("voided_at")}
        if(quote!=null){
            Text(month+" · "+quote.getString("plan_name")+" · "+quote.getString("currency")+" "+
                quote.getLong("estimate_minor")+" minor units")
            TextButton({
                val request=JSONObject().put("action","void").put("id",quote.getString("id")).put("consent",true)
                pending="Void the "+quote.getString("plan_name")+" estimate for "+month+"?" to JSONObject().put("quote",request)
            },enabled=ready){Text("Void estimate for "+month)}
        }else if(enabled){
            TextButton({
                val request=JSONObject().put("action","create").put("id",UUID.randomUUID().toString())
                    .put("statement_id",id).put("plan_name",name.trim()).put("currency",currency)
                    .put("seats",count).put("monthly_unit_minor",price).put("consent",true)
                val question="Save "+name.trim()+" for "+month+"? "+count+" seats × "+price+" = "+
                    (price.toLong()*count)+" "+currency+" minor units. Nothing due."
                pending=question to JSONObject().put("quote",request)
            },enabled=ready&&valid){Text("Estimate for "+month)}
        }
    }
    pending?.let{(text,command)->
        AlertDialog(onDismissRequest={pending=null},title={Text("Internal reporting")},text={Text(text)},
            confirmButton={TextButton({pending=null;send(command)},enabled=ready){Text("Confirm")}},
            dismissButton={TextButton({pending=null}){Text("Cancel")}})
    }
}
