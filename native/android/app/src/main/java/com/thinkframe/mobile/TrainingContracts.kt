package com.thinkframe.mobile

import org.json.JSONArray
import org.json.JSONObject
import java.security.MessageDigest
import java.time.OffsetDateTime
import java.util.UUID

internal fun trainingRows(array:JSONArray)=List(array.length()){array.getJSONObject(it)}
internal fun trainingTime(value:String)=OffsetDateTime.parse(value).toInstant()
private fun trainingDigest(value:String)=Regex("^[a-f0-9]{64}$").matches(value)
private fun trainingId(value:String){require(UUID.fromString(value).toString()==value)}
private fun trainingInt(row:JSONObject,key:String,min:Long,max:Long):Long {
    val value=row.get(key);require(value is Int||value is Long)
    return (value as Number).toLong().also{require(it in min..max)}
}
private fun trainingBool(row:JSONObject,key:String)=requireNotNull(row.get(key) as? Boolean)
private fun trainingNullable(row:JSONObject,key:String):String?=if(row.get(key)===JSONObject.NULL)null else row.getString(key)
private fun trainingString(value:String):String=buildString {
    append('"')
    for(char in value)when(char){
        '"'->append("\\\"");'\\'->append("\\\\");'\b'->append("\\b");'\t'->append("\\t")
        '\n'->append("\\n");'\u000c'->append("\\f");'\r'->append("\\r")
        else->if(char.code<32)append("\\u%04x".format(char.code))else append(char)
    }
    append('"')
}
private fun trainingCanonical(value:Any?):String=when(value){
    null,JSONObject.NULL->"null"
    is String->trainingString(value)
    is Boolean->if(value)"true" else "false"
    is Int->value.toString()
    is Long->{require(value in -9007199254740991L..9007199254740991L);value.toString()}
    is JSONArray->(0 until value.length()).joinToString(",","[","]"){trainingCanonical(value.get(it))}
    is JSONObject->value.keys().asSequence().toList().sorted().joinToString(",","{","}"){trainingString(it)+":"+trainingCanonical(value.get(it))}
    else->error("Invalid canonical training value")
}
private fun trainingFingerprint(value:Any)=MessageDigest.getInstance("SHA-256").digest(trainingCanonical(value).toByteArray(Charsets.UTF_8)).joinToString(""){"%02x".format(it)}
private fun trainingScope(value:JSONObject,workspace:String,actor:String){require(value.getString("workspace_id")==workspace&&value.getString("actor_id")==actor)}

private fun trainingProfile(value:JSONObject,workspace:String,actor:String,digest:String){
    trainingScope(value,workspace,actor);trainingId(value.getString("id"))
    require(value.getString("schema")=="thinkframe.training-profile.v1"&&trainingBool(value,"approved_for_training")&&trainingFingerprint(value)==digest)
    require(Regex("^[A-Za-z0-9][A-Za-z0-9._/-]{0,95}$").matches(value.getString("model_id"))&&Regex("^[A-Za-z0-9._-]{1,80}$").matches(value.getString("model_revision")))
    listOf("model_manifest_sha256","dataset_sha256","dataset_manifest_sha256").forEach{require(trainingDigest(value.getString(it)))}
    trainingNullable(value,"resume_manifest_sha256")?.let{require(trainingDigest(it))}
    require(value.getString("mode") in listOf("classification","causal-lm"))
    trainingInt(value,"labels",2,32);trainingInt(value,"epochs",1,3);trainingInt(value,"batch_size",1,8)
    trainingInt(value,"max_steps",1,15000);trainingInt(value,"max_seconds",30,7200)
    if(!value.isNull("last_blocks"))trainingInt(value,"last_blocks",1,8)
    trainingBool(value,"save_resume_state")
    require(Regex("^(cpu|GPU-[a-f0-9]{8}(?:-[a-f0-9]{4}){3}-[a-f0-9]{12})$").matches(value.getString("device"))&&value.getString("device")!="GPU-00000000-0000-0000-0000-000000000000")
    trainingInt(value,"memory_mib",512,32768);trainingInt(value,"storage_bytes",1048576,34359738368);trainingInt(value,"retention_hours",24,168)
    val runtime=value.getJSONObject("runtime")
    require(runtime.getString("torch") in listOf("2.9.1","2.9.1+cpu","2.9.1+cu128")&&runtime.getString("transformers")=="4.57.1"&&runtime.getString("safetensors")=="0.6.2")
    require(Regex("^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z$").matches(value.getString("expires_at")))
    trainingTime(value.getString("expires_at"))
    val reference=value.getString("review_reference");require(reference.codePointCount(0,reference.length) in 1..200&&reference.none{it.code<32||it.code==127})
}

internal fun confirmedTraining(raw:String,workspace:String,actor:String,command:JSONObject):JSONObject {
    val view=JSONObject(raw);val action=command.getString("action")
    trainingScope(view,workspace,actor)
    require(view.getString("schema")=="thinkframe.training.v1"&&view.getString("action")==action&&
        action in listOf("list","review","submit","read","cancel","erase")&&!trainingBool(view,"activated")&&
        (!trainingBool(view,"reused")||action=="submit"))
    val id=if(command.has("id"))command.getString("id")else null
    id?.let(::trainingId)
    require(trainingNullable(view,"command_id")==id&&trainingNullable(view,"profile_sha256")==command.optString("profile_sha256").takeIf{it.isNotEmpty()}&&
        trainingNullable(view,"decision_digest")==command.optString("decision_digest").takeIf{it.isNotEmpty()})
    val mapping=view.getJSONArray("policy_mapping")
    require(mapping.length()==3&&List(3){mapping.getString(it)}==listOf("local_inference","cpu_compute_or_gpu_compute","workspace_job_and_time_limits"))
    val profiles=trainingRows(view.getJSONArray("profiles"));val jobs=trainingRows(view.getJSONArray("jobs"))
    require(profiles.size<=16&&jobs.size<=30&&profiles.map{it.getString("profile_sha256")}.distinct().size==profiles.size&&
        profiles.map{it.getJSONObject("profile").getString("id")}.distinct().size==profiles.size&&jobs.map{it.getString("id")}.distinct().size==jobs.size)
    profiles.forEach{offer->
        val profile=offer.getJSONObject("profile");trainingProfile(profile,workspace,actor,offer.getString("profile_sha256"))
        require(trainingDigest(offer.getString("registry_sha256"))&&!trainingBool(offer,"execution_authorized"))
        trainingBool(offer,"capacity_available")
        require(trainingTime(profile.getString("expires_at")).isAfter(trainingTime(offer.getString("observed_at"))))
    }
    jobs.forEach{job->
        trainingScope(job,workspace,actor);trainingId(job.getString("id"))
        val state=job.getString("state");val fence=trainingInt(job,"fence",0,9007199254740991)
        val dispatch=if(job.isNull("dispatch_fence"))null else trainingInt(job,"dispatch_fence",1,9007199254740991)
        if(job.has("platform_review"))require(job.getString("platform_review") in listOf("awaiting_review","approved","paused","expired","dispatched","closed"))
        val release=trainingBool(job,"release_unconfirmed");val profile=job.optJSONObject("profile");val receipt=job.optJSONObject("receipt")
        require(state in listOf("queued","running","succeeded","failed","cancelled","reconciliation_required")&&!trainingBool(job,"activated")&&
            (dispatch==null||dispatch==fence)&&(!release||dispatch!=null&&receipt==null)&&(state!="queued"||dispatch==null)&&
            (job.isNull("erased_at")||!job.isNull("erase_requested_at")&&profile==null&&receipt==null))
        trainingInt(job,"attempt",0,2);trainingBool(job,"cancel_requested")
        listOf("profile_sha256","registry_sha256").forEach{require(trainingDigest(job.getString(it)))}
        trainingNullable(job,"receipt_digest")?.let{require(trainingDigest(it))}
        trainingNullable(job,"error_code")?.let{require(Regex("^[A-Z][A-Z0-9_]{0,63}$").matches(it))}
        val created=trainingTime(job.getString("created_at"));val deadline=trainingTime(job.getString("deadline"));val retention=trainingTime(job.getString("retained_until"))
        require(!deadline.isBefore(created)&&!retention.isBefore(deadline))
        trainingNullable(job,"erase_requested_at")?.let(::trainingTime);trainingNullable(job,"erased_at")?.let(::trainingTime)
        profile?.let{trainingProfile(it,workspace,actor,job.getString("profile_sha256"))}
        val intervals=trainingRows(job.getJSONArray("compute_intervals"));require(intervals.size<=2&&intervals.map{it.getLong("fence")}.distinct().size==intervals.size)
        intervals.forEach{interval->
            trainingInt(interval,"fence",1,fence)
            val started=trainingTime(interval.getString("started"));val reserved=trainingTime(interval.getString("reserved_until"))
            require(!started.isBefore(created)&&!reserved.isBefore(started)&&interval.getString("device_class") in listOf("cpu","cuda"))
            trainingNullable(interval,"closed")?.let{val closed=trainingTime(it);require(!closed.isBefore(started)&&!closed.isAfter(reserved))}
            trainingNullable(interval,"outcome")?.let{require(it in listOf("interrupted","succeeded","failed","cancelled","reconciliation_required"))}
            if(!interval.isNull("reserved_time_ms"))trainingInt(interval,"reserved_time_ms",0,9007199254740991)
            if(profile!=null)require(interval.getString("device_class")==if(profile.getString("device")=="cpu")"cpu"else"cuda")
        }
        if(receipt!=null){
            requireNotNull(profile);trainingScope(receipt,workspace,actor)
            require(receipt.getString("schema")=="thinkframe.training-receipt.v1"&&receipt.getString("job_id")==job.getString("id")&&
                trainingInt(receipt,"fence",1,9007199254740991)==dispatch&&receipt.getString("profile_sha256")==job.getString("profile_sha256")&&
                receipt.getString("registry_sha256")==job.getString("registry_sha256")&&receipt.getString("device")==profile.getString("device")&&
                !release&&state !in listOf("queued","running","reconciliation_required")&&trainingBool(receipt,"process_reaped")&&!trainingBool(receipt,"activated")&&
                trainingFingerprint(receipt)==job.getString("receipt_digest"))
            val outcome=receipt.getString("outcome");val finished=trainingTime(receipt.getString("finished_at"))
            require(outcome in listOf("succeeded","failed","interrupted","cancelled","storage_limit","deadline_exceeded","not_started")&&
                !finished.isBefore(trainingTime(receipt.getString("started_at")))&&(outcome=="succeeded")==!receipt.isNull("training_manifest_sha256")&&
                (state!="succeeded"||outcome=="succeeded"))
            trainingInt(receipt,"elapsed_ms",0,7260000);trainingInt(receipt,"child_cpu_ms",0,58080000)
            val storage=if(receipt.isNull("storage_bytes"))null else trainingInt(receipt,"storage_bytes",0,34376515584)
            trainingNullable(receipt,"training_manifest_sha256")?.let{require(trainingDigest(it))}
            if(outcome=="succeeded")require(storage!=null&&storage<=profile.getLong("storage_bytes")&&!finished.isAfter(deadline))
            val checkpoints=trainingRows(receipt.getJSONArray("checkpoints"));require(checkpoints.size<=3&&checkpoints.map{it.getInt("epoch")}.distinct().size==checkpoints.size)
            checkpoints.forEach{row->trainingInt(row,"epoch",1,profile.getLong("epochs"));trainingInt(row,"steps",1,profile.getLong("max_steps"));require(trainingDigest(row.getString("manifest_sha256")));trainingBool(row,"resumable")}
        }
    }
    val review=view.optJSONObject("review")
    if(review!=null){
        val profile=review.getJSONObject("profile");trainingProfile(profile,workspace,actor,review.getString("profile_sha256"));trainingScope(review,workspace,actor)
        val route=review.getJSONObject("route");trainingScope(route,workspace,actor)
        require(action in listOf("review","submit")&&review.getString("schema")=="thinkframe.training-review.v1"&&review.getString("job_id")==id&&
            review.getString("profile_sha256")==command.getString("profile_sha256")&&!trainingBool(review,"execution_authorized")&&
            trainingDigest(review.getString("registry_sha256"))&&route.getString("mode")=="training"&&
            route.getString("profile_sha256")==review.getString("profile_sha256")&&route.getString("registry_sha256")==review.getString("registry_sha256")&&
            route.getString("artifact_digest")==profile.getString("model_manifest_sha256")&&route.getString("device")==profile.getString("device"))
        if(!review.isNull("policy_revision"))trainingInt(review,"policy_revision",1,2147483647)
        val contract=JSONObject(review.toString());contract.remove("decision_digest")
        require(trainingFingerprint(contract)==review.getString("decision_digest")&&(action!="submit"||review.getString("decision_digest")==command.getString("decision_digest")))
    }else require(action!="review")
    if(action in listOf("submit","read","cancel","erase"))require(jobs.size==1&&jobs[0].getString("id")==id)
    if(action=="submit")require(jobs[0].getString("profile_sha256")==command.getString("profile_sha256")&&(review==null||jobs[0].getString("registry_sha256")==review.getString("registry_sha256")))
    return view
}
