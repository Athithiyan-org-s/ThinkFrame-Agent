package com.thinkframe.mobile

import org.json.JSONArray
import org.json.JSONObject
import java.time.Duration
import java.time.Instant
import java.time.OffsetDateTime
import java.util.UUID

internal fun auditMoment(value:String):Instant {
    require(value.matches(Regex("[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}(?:\\.[0-9]{1,6})?(?:Z|[+-][0-9]{2}:[0-9]{2})")))
    return OffsetDateTime.parse(value).toInstant()
}
private fun auditUUID(value:String){require(UUID.fromString(value).toString()==value)}
private fun exactAuditFields(value:JSONObject,fields:Set<String>){require(value.keys().asSequence().toSet()==fields)}
internal data class AuditCursor(val createdAt:String,val id:String){
    fun compare(other:AuditCursor):Int {val time=auditMoment(createdAt).compareTo(auditMoment(other.createdAt));return if(time==0)id.compareTo(other.id) else time}
    fun encode()=JSONObject().put("created_at",createdAt).put("id",id)
}
internal data class AuditQuery(val scope:String,val organization:String?,val selectedWorkspace:String?,val start:String?,val end:String?,
    val category:String?,val limit:Int,val before:AuditCursor?){
    fun validate(workspace:String){
        require(scope in listOf("workspace","organization")&&limit in 1..100&&
            (category==null||category.matches(Regex("[a-z][a-z0-9]{0,31}"))))
        before?.let{auditUUID(it.id);auditMoment(it.createdAt)}
        if(scope=="workspace")require(organization==null&&selectedWorkspace==null&&start==null&&end==null)
        else{
            auditUUID(checkNotNull(organization));require(selectedWorkspace==null||selectedWorkspace==workspace)
            val first=auditMoment(checkNotNull(start));val last=auditMoment(checkNotNull(end));val duration=Duration.between(first,last)
            require(!duration.isNegative&&!duration.isZero&&duration<=Duration.ofDays(31))
            before?.let{val at=auditMoment(it.createdAt);require(!at.isBefore(first)&&at.isBefore(last))}
        }
    }
    fun parameters()=linkedMapOf("limit" to limit.toString()).apply{
        start?.let{put("from_created_at",it)};end?.let{put("to_created_at",it)};category?.let{put("category",it)}
        selectedWorkspace?.let{put("workspace_id",it)};before?.let{put("before_created_at",it.createdAt);put("before_id",it.id)}
    }
    fun encode()=JSONObject().put("scope",scope).put("organization_id",organization?:JSONObject.NULL).put("selected_workspace_id",selectedWorkspace?:JSONObject.NULL)
        .put("from_created_at",start?:JSONObject.NULL).put("to_created_at",end?:JSONObject.NULL).put("category",category?:JSONObject.NULL)
        .put("limit",limit).put("before_created_at",before?.createdAt?:JSONObject.NULL).put("before_id",before?.id?:JSONObject.NULL)
}
internal data class AuditEvent(val id:String,val actor:String?,val workspace:String,val type:String,val createdAt:String){
    val cursor get()=AuditCursor(createdAt,id)
    fun encode()=JSONObject().put("id",id).put("actor_user_id",actor?:JSONObject.NULL).put("workspace_id",workspace).put("event_type",type).put("created_at",createdAt)
}
internal data class AuditPage(val events:List<AuditEvent>,val next:AuditCursor?){
    fun encode()=JSONObject().put("events",JSONArray(events.map{it.encode()})).put("next_cursor",next?.encode()?:JSONObject.NULL)
}
internal data class NativeAuditPage(val actor:String,val workspace:String,val organization:String?,val query:AuditQuery,val scope:List<String>,val page:AuditPage){
    fun export():ByteArray=JSONObject().put("schema","thinkframe.native-audit-export.v1").put("actor_id",actor).put("workspace_id",workspace)
        .put("organization_id",organization?:JSONObject.NULL).put("scope_workspaces",JSONArray(scope)).put("query",query.encode()).put("page",page.encode())
        .put("exported_at",Instant.now().toString()).put("history_complete",false).put("content","content_free_event_metadata")
        .put("provenance","authenticated_activity_read").toString(2).toByteArray(Charsets.UTF_8)
}

internal fun auditAuthorizedScope(raw:String,workspace:String,query:AuditQuery):List<String>{
    val rows=JSONObject(raw).getJSONArray("workspaces");require(rows.length()<=1000)
    val seen=mutableSetOf<String>();val eligible=sortedSetOf<String>();var anchor=false
    repeat(rows.length()){index->
        val row=rows.getJSONObject(index);val id=row.getString("workspace_id");auditUUID(id)
        require(seen.add(id)&&row.getString("status")=="active"&&row.getString("role") in listOf("owner","admin","manager","member","viewer"))
        val details=row.optJSONObject("workspaces");require(details==null||details.getString("id")==id)
        val administrator=row.getString("role") in listOf("owner","admin")
        if(id==workspace){
            require(administrator);anchor=true
            if(query.organization!=null)require(details!=null&&details.getString("kind")=="organization"&&details.getString("organization_id")==query.organization)
        }
        if(query.organization!=null&&administrator&&details!=null&&details.optString("kind")=="organization"&&details.optString("organization_id")==query.organization)eligible.add(id)
    }
    require(anchor)
    if(query.scope=="workspace"||query.selectedWorkspace!=null)return listOf(workspace)
    require(eligible.size in 1..100&&workspace in eligible);return eligible.toList()
}
internal fun confirmedAuditPage(raw:String,scope:List<String>,query:AuditQuery):AuditPage {
    val root=JSONObject(raw);exactAuditFields(root,setOf("events","next_cursor"));val rows=root.getJSONArray("events");require(rows.length()<=query.limit)
    val seen=mutableSetOf<String>();var previous=query.before
    val events=List(rows.length()){index->
        val row=rows.getJSONObject(index);exactAuditFields(row,setOf("id","actor_user_id","workspace_id","event_type","created_at"))
        val id=row.getString("id");auditUUID(id);require(seen.add(id));val workspace=row.getString("workspace_id");require(workspace in scope)
        val actor=if(row.isNull("actor_user_id"))null else row.getString("actor_user_id").also(::auditUUID)
        val type=row.getString("event_type");require(type.matches(Regex("[a-zA-Z0-9_.:-]{1,128}")))
        val created=row.getString("created_at");val time=auditMoment(created);val event=AuditEvent(id,actor,workspace,type,created)
        previous?.let{require(event.cursor.compare(it)<0)};previous=event.cursor
        require(query.category==null||type.startsWith(query.category+"."))
        if(query.scope=="organization")require(!time.isBefore(auditMoment(checkNotNull(query.start)))&&time.isBefore(auditMoment(checkNotNull(query.end))))
        event
    }
    val next=if(root.isNull("next_cursor"))null else root.getJSONObject("next_cursor").let{row->
        exactAuditFields(row,setOf("created_at","id"));val id=row.getString("id");auditUUID(id);val cursor=AuditCursor(row.getString("created_at"),id)
        require(events.size==query.limit&&cursor.compare(events.last().cursor)==0);cursor
    }
    return AuditPage(events,next)
}
