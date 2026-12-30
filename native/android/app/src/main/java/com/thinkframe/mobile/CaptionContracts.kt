package com.thinkframe.mobile

import android.util.Base64
import org.json.JSONArray
import org.json.JSONObject
import java.security.MessageDigest
import java.time.OffsetDateTime
import java.util.UUID

internal data class CaptionLimits(val version:Int,val maxCues:Int,val maxBytes:Int,val durationMs:Int)
internal fun requireCaptionLimits(row:JSONObject,streaming:Boolean):CaptionLimits {
    val keys=listOf("version","max_cues","max_bytes","duration_ms")
    require(row.keys().asSequence().toSet()==keys.toSet() && keys.all{row.get(it) is Int})
    val value=CaptionLimits(row.getInt("version"),row.getInt("max_cues"),row.getInt("max_bytes"),row.getInt("duration_ms"))
    require(value.version==(if(streaming)2 else 1) && value.maxCues==(if(streaming)2048 else 128) &&
        value.maxBytes==(if(streaming)262144 else 16384) && value.durationMs in (if(streaming)20000 else 1)..(if(streaming)600000 else 120000))
    return value
}

internal fun captionRows(rows:JSONArray)=List(rows.length()){rows.getJSONObject(it)}
internal fun captionLanguage(row:JSONObject):String?=if(row.isNull("language"))null else row.getString("language")
internal fun captionTextValid(text:String)=text.isNotBlank()&&text.encodeToByteArray().size<=384&&text.none{it.isISOControl()||it in "<>&"}&&"-->" !in text
internal fun captionOrigin(row:JSONObject)=if(row.getString("origin")=="user_edited")"User-edited text" else if(row.getInt("revision")==0)"Generated original" else "Adopted generated track"
private val generationKeys=listOf("job_id","source_object","source_version","source_token","source_sha256","sha256","receipt_digest","model","model_revision","model_digest","device","format","bytes","language","created_at","expires_at")
internal fun captionSameGeneration(first:JSONObject?,second:JSONObject?):Boolean=when{
    first==null||second==null->first==null&&second==null
    else->generationKeys.all{first.get(it)==second.get(it)}
}
internal fun requireCaptionGeneration(row:JSONObject,limits:CaptionLimits){
    UUID.fromString(row.getString("job_id"));UUID.fromString(row.getString("source_object"))
    val version=row.getString("source_version")
    require(version.length in 1..256&&version.all{it.code in 32..126})
    listOf("source_token","source_sha256","sha256","receipt_digest","model_digest").forEach{require(Regex("^[a-f0-9]{64}$").matches(row.getString(it)))}
    require(Regex("^[A-Za-z0-9][A-Za-z0-9._/-]{0,95}$").matches(row.getString("model"))&&
        Regex("^[A-Za-z0-9._-]{1,80}$").matches(row.getString("model_revision"))&&Regex("^(cpu|GPU-[a-f0-9-]{36})$").matches(row.getString("device"))&&
        row.getString("format") in listOf("srt","vtt")&&row.getInt("bytes") in 44..limits.maxBytes)
    captionLanguage(row)?.let{require(Regex("^[A-Za-z]{2,8}(?:-[A-Za-z0-9]{1,8}){0,3}$").matches(it))}
    require(OffsetDateTime.parse(row.getString("expires_at")).isAfter(OffsetDateTime.parse(row.getString("created_at"))))
}
internal fun requireCaptionCues(cues:List<JSONObject>,limits:CaptionLimits){
    require(cues.size in 1..limits.maxCues&&cues.withIndex().all{(index,cue)->cue.getInt("ordinal")==index+1&&cue.getInt("start_ms")>=0&&
        cue.getInt("end_ms")>cue.getInt("start_ms")&&cue.getInt("end_ms")<=limits.durationMs&&
        (index==0||cue.getInt("start_ms")>=cues[index-1].getInt("end_ms"))&&cue.getString("text").encodeToByteArray().size in 1..384})
}
internal fun captionArtifactBytes(artifact:JSONObject,job:String,revision:Int,limits:CaptionLimits):ByteArray{
    val format=artifact.getString("format");val encoded=artifact.getString("data")
    require(format in listOf("srt","vtt")&&encoded.length<=((limits.maxBytes+2)/3)*4&&artifact.getString("mime")==if(format=="srt")"application/x-subrip" else "text/vtt")
    val bytes=Base64.decode(encoded,Base64.NO_WRAP)
    require(bytes.size in 44..limits.maxBytes&&bytes.size==artifact.getInt("bytes")&&Base64.encodeToString(bytes,Base64.NO_WRAP)==encoded&&
        MessageDigest.getInstance("SHA-256").digest(bytes).joinToString(""){"%02x".format(it)}==artifact.getString("sha256")&&
        artifact.getString("filename")=="thinkframe-captions-$job-r$revision.$format")
    return bytes
}
private fun requireCaptionSummary(row:JSONObject,limits:CaptionLimits){
    val revision=row.getInt("revision");val timing=row.getInt("timing_revision");val bytes=row.getInt("bytes");val available=requireNotNull(row.get("available") as? Boolean)
    val origin=row.getString("origin");val language=captionLanguage(row);val generation=row.optJSONObject("generation")
    require(revision in 0..64&&timing in 0..63&&Regex("^[a-f0-9]{64}$").matches(row.getString("sha256"))&&
        row.getString("mime") in listOf("application/x-subrip","text/vtt")&&origin in listOf("generated","user_edited")&&available==row.isNull("erased_at")&&
        (if(available)bytes in 44..limits.maxBytes else bytes==0)&&row.getString("language_origin")==if(language==null)"unspecified" else if(origin=="generated")"model_reported" else "user_supplied")
    if(language!=null)require(Regex("^[A-Za-z]{2,8}(?:-[A-Za-z0-9]{1,8}){0,3}$").matches(language))
    OffsetDateTime.parse(row.getString("created_at"));if(!row.isNull("erased_at"))OffsetDateTime.parse(row.getString("erased_at"))
    generation?.let{requireCaptionGeneration(it,limits)}
    if(revision==0)require(origin=="generated"&&timing==0&&generation==null&&available==true)
    else if(origin=="generated"){
        require(timing==revision&&generation!=null&&row.getString("sha256")==generation.getString("sha256")&&language==captionLanguage(generation)&&
            row.getString("mime")==(if(generation.getString("format")=="srt")"application/x-subrip" else "text/vtt")&&(!available||bytes==generation.getInt("bytes")))
    }else require(if(timing==0)generation==null else timing<revision&&generation!=null)
}
private fun sameCaptionSummary(first:JSONObject,second:JSONObject):Boolean=
    listOf("revision","sha256","mime","bytes","origin","language","language_origin","created_at","timing_revision","available","erased_at").all{first.get(it)==second.get(it)}&&
        captionSameGeneration(first.optJSONObject("generation"),second.optJSONObject("generation"))

internal fun requireCaptionHistory(value:JSONObject,workspace:String,actor:String,job:String,generated:String,sourceToken:String,sourceDigest:String,streaming:Boolean=false){
    require(value.getString("workspace_id")==workspace&&value.getString("actor_id")==actor&&value.getString("job_id")==job&&
        value.getString("generated_sha256")==generated&&value.getString("source_token")==sourceToken&&value.getString("source_sha256")==sourceDigest)
    val limits=requireCaptionLimits(value.getJSONObject("limits"),streaming)
    val version=value.getInt("version");val head=value.getInt("head_revision");val history=captionRows(value.getJSONArray("history"))
    OffsetDateTime.parse(value.getString("expires_at"))
    listOf("source_token","source_sha256","generated_sha256","head_sha256").forEach{require(Regex("^[a-f0-9]{64}$").matches(value.getString(it)))}
    require(version in 0..64&&head in 0..version&&history.size in 1..65&&history.first().getInt("revision")==0&&history.first().getString("sha256")==generated&&
        history.last().getInt("revision")==head&&history.last().getString("sha256")==value.getString("head_sha256")&&
        history.withIndex().all{(index,row)->row.getInt("revision")<=version&&(index==0||row.getInt("revision")>history[index-1].getInt("revision"))})
    history.forEach{row->
        requireCaptionSummary(row,limits)
        row.optJSONObject("generation")?.let{generation->require(generation.getString("job_id")!=job&&generation.getString("source_token")==sourceToken&&generation.getString("source_sha256")==sourceDigest)}
    }
    val selected=value.optJSONObject("selected")
    if(selected==null){require(value.isNull("export"));return}
    requireCaptionSummary(selected,limits)
    require(selected.getBoolean("available")&&history.any{sameCaptionSummary(it,selected)})
    requireCaptionCues(captionRows(selected.getJSONArray("cues")),limits)
    captionArtifactBytes(value.getJSONObject("export"),job,selected.getInt("revision"),limits)
}
