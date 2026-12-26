package com.thinkframe.mobile

import org.json.JSONArray
import org.json.JSONObject
import java.security.MessageDigest
import java.time.Instant
import java.time.OffsetDateTime
import java.util.UUID

internal fun knowledgeLifecycleTime(value:String):Instant=OffsetDateTime.parse(value).toInstant()
internal fun knowledgeLifecycleRows(value:JSONArray):List<JSONObject>{require(value.length()<=50);return List(value.length()){value.getJSONObject(it)}}
private fun knowledgeUUID(value:String){require(UUID.fromString(value).toString()==value)}
private fun knowledgeSHA(value:String){require(value.matches(Regex("[a-f0-9]{64}")))}
private fun JSONObject.exactBoolean(name:String):Boolean {val value=get(name);require(value is Boolean);return value}
private fun JSONObject.exactInteger(name:String,min:Long,max:Long):Long {
    val value=get(name);require(value is Int||value is Long);val integer=(value as Number).toLong();require(integer in min..max);return integer
}
private fun JSONObject.nullableString(name:String):String?=if(isNull(name))null else getString(name)
private fun knowledgeCompare(left:JSONObject,right:JSONObject):Int {
    val time=knowledgeLifecycleTime(left.getString("created_at")).compareTo(knowledgeLifecycleTime(right.getString("created_at")))
    if(time!=0)return time
    val kind=left.getString("source_kind").compareTo(right.getString("source_kind"));if(kind!=0)return kind
    return left.getString("source_id").compareTo(right.getString("source_id"))
}
internal fun knowledgeLifecycleCursor(source:JSONObject)=JSONObject().put("created_at",source.getString("created_at"))
    .put("source_kind",source.getString("source_kind")).put("source_id",source.getString("source_id"))

internal fun confirmedKnowledgeLifecycle(raw:String,workspace:String,actor:String,command:JSONObject):JSONObject {
    val value=JSONObject(raw);val action=command.getString("action");val mutation=action in listOf("retention","forget")
    require(action in listOf("list","read","citation","retention","forget"))
    require(value.getString("schema")=="thinkframe.knowledge-lifecycle.v1"&&value.getString("workspace_id")==workspace&&value.getString("actor_id")==actor&&value.getString("action")==action)
    for(key in listOf("command_id","source_kind","source_id"))require(value.nullableString(key)==command.nullableString(key))
    require(value.exactInteger("retention_max_days",90,90)==90L&&value.exactBoolean("historical_copies_retained"))
    require(!value.exactBoolean("reused")||mutation)
    val source=value.optJSONObject("source");val citation=value.optJSONObject("citation");val receipt=value.optJSONObject("receipt")
    require((receipt!=null)==mutation)
    val sources=knowledgeLifecycleRows(value.getJSONArray("sources"));val history=knowledgeLifecycleRows(value.getJSONArray("history"))
    require(sources.map{it.getString("source_kind")+it.getString("source_id")}.toSet().size==sources.size)
    require(history.map{it.getString("command_id")}.toSet().size==history.size)
    fun checkSource(row:JSONObject){
        val kind=row.getString("source_kind");require(kind in listOf("document","memory"));require(row.getString("workspace_id")==workspace)
        knowledgeUUID(row.getString("source_id"));knowledgeUUID(row.getString("author_id"));knowledgeSHA(row.getString("source_digest"))
        row.exactInteger("lifecycle_revision",1,2147483647);val label=row.getString("label");require(label.codePointCount(0,label.length) in 1..160)
        require(row.getString("visibility") in listOf("private","workspace")&&row.getString("state") in listOf("live","expired"));row.exactBoolean("editable")
        if(row.getString("visibility")=="private"||row.getString("state")=="expired")require(row.getString("author_id")==actor)
        val chunks=row.exactInteger("chunk_count",0,512)
        if(kind=="memory")require(row.isNull("media_type")&&chunks==0L) else require(row.getString("media_type") in listOf("text/plain","text/markdown"))
        val created=knowledgeLifecycleTime(row.getString("created_at"));val expiry=knowledgeLifecycleTime(row.getString("expires_at"))
        require(expiry.isAfter(created)&&knowledgeLifecycleTime(row.getString("retention_ceiling"))==created.plusSeconds(90L*86400))
    }
    fun checkReceipt(row:JSONObject){
        require(row.getString("schema")=="thinkframe.knowledge-lifecycle-receipt.v1"&&row.getString("workspace_id")==workspace&&row.getString("actor_id")==actor)
        knowledgeUUID(row.getString("command_id"));knowledgeUUID(row.getString("source_id"));knowledgeSHA(row.getString("source_digest"))
        require(row.getString("source_kind") in listOf("document","memory"));val operation=row.getString("action");require(operation in listOf("retention","forget"))
        val previous=row.exactInteger("previous_revision",1,2147483646);require(row.exactInteger("revision",1,2147483647)==previous+1)
        knowledgeLifecycleTime(row.getString("previous_expires_at"));knowledgeLifecycleTime(row.getString("created_at"))
        require(row.exactBoolean("historical_copies_retained")&&row.exactBoolean("payload_erased")== (operation=="forget")&&row.isNull("expires_at")== (operation=="forget"))
        if(operation=="retention")knowledgeLifecycleTime(row.getString("expires_at"))
    }
    sources.forEach(::checkSource);history.forEach(::checkReceipt)
    if(source!=null){checkSource(source);require(source.getString("source_id")==command.getString("source_id")&&source.getString("source_kind")==command.getString("source_kind"))}
    if(action=="list"){
        require(source==null&&citation==null&&value.isNull("source_id")&&value.isNull("source_kind"))
        var previous=command.optJSONObject("before")
        sources.forEach{row->previous?.let{require(knowledgeCompare(row,it)<0)};previous=row}
        value.optJSONObject("next_cursor")?.let{cursor->require(sources.size==50&&knowledgeCompare(cursor,sources.last())==0)}
    }else require(sources.isEmpty()&&value.isNull("next_cursor"))
    if(action=="read"||action=="retention"&&!value.getBoolean("reused"))require(source!=null)
    if(action=="forget")require(source==null)
    if(action=="citation"){
        require(source!=null&&citation!=null&&source.getString("source_kind")=="document"&&source.getString("state")=="live")
        require(citation.getString("document_id")==source.getString("source_id")&&citation.getString("workspace_id")==workspace&&citation.getString("author_id")==source.getString("author_id"))
        require(citation.getString("revision")==source.getString("source_digest")&&citation.exactInteger("ordinal",0,511)==command.getInt("ordinal").toLong())
        require(citation.getInt("ordinal")<source.getInt("chunk_count"))
        val start=citation.exactInteger("start_character",0,262143);val end=citation.exactInteger("end_character",1,262144)
        val content=citation.getString("content");val points=content.codePointCount(0,content.length);require(points in 1..1024&&end-start==points.toLong())
        val digest=MessageDigest.getInstance("SHA-256").digest(content.toByteArray(Charsets.UTF_8)).joinToString(""){"%02x".format(it.toInt() and 255)}
        require(digest==citation.getString("content_digest")&&citation.getString("title")==source.getString("label")&&citation.getString("visibility")==source.getString("visibility"))
        for(key in listOf("created_at","expires_at"))require(knowledgeLifecycleTime(citation.getString(key))==knowledgeLifecycleTime(source.getString(key)))
    }else require(citation==null)
    if(receipt!=null){
        checkReceipt(receipt)
        for(key in listOf("command_id","source_kind","source_id","source_digest","action"))require(receipt.getString(key)==command.getString(key))
        require(receipt.getInt("previous_revision")==command.getInt("expected_revision"))
        if(action=="retention")require(knowledgeLifecycleTime(receipt.getString("expires_at"))==knowledgeLifecycleTime(command.getString("expires_at")))
        if(source!=null){
            require(source.getString("source_digest")==receipt.getString("source_digest")&&source.getInt("lifecycle_revision")>=receipt.getInt("revision"))
            if(source.getInt("lifecycle_revision")==receipt.getInt("revision"))require(knowledgeLifecycleTime(source.getString("expires_at"))==knowledgeLifecycleTime(receipt.getString("expires_at")))
        }
    }
    return value
}
