package com.thinkframe.mobile

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.unit.dp
import java.util.UUID
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.launch
import org.json.JSONObject

private data class IndexSource(val id:String, val title:String, val revision:String, val publication:String?)
private data class IndexPair(val kind:String, val left:String, val right:String, val exact:Boolean, val score:Double)
private data class IndexReview(val actor:String, val docs:Map<String,IndexSource>, val pairs:List<IndexPair>, val truncated:Boolean)

private fun JSONObject.indexID(field:String):String {
    val value=get(field) as String
    require(UUID.fromString(value).toString()==value)
    return value
}

private fun decodeIndexReview(data:JSONObject, workspace:String, actor:String):IndexReview {
    require(data.indexID("actor_id")==actor && data.indexID("workspace_id")==workspace)
    val documents=data.getJSONArray("documents")
    val matches=data.getJSONArray("matches")
    require(documents.length()<=100 && matches.length()<=50)
    val docs=mutableMapOf<String,IndexSource>()
    repeat(documents.length()){ n ->
        val row=documents.getJSONObject(n)
        val id=row.indexID("id")
        val title=row.get("title") as String
        val revision=row.get("revision") as String
        require(id !in docs && title.codePointCount(0,title.length) in 1..160 && revision.matches(Regex("[a-f0-9]{64}")))
        val publication=if(row.get("publication_id")==JSONObject.NULL) null else row.indexID("publication_id")
        docs[id]=IndexSource(id,title,revision,publication)
    }
    val pairs=List(matches.length()){ n ->
        val row=matches.getJSONObject(n)
        val kind=row.getString("kind")
        val left=row.indexID("left_id")
        val right=row.indexID("right_id")
        val score=(row.get("similarity") as Number).toDouble()
        val method=row.getString("method")
        require(left<right && score in 0.85..1.0 && (method=="cosine" || (method=="exact" && score==1.0)))
        require((kind=="memory" && method=="exact") || (kind=="document" && left in docs && right in docs))
        IndexPair(kind,left,right,method=="exact",score)
    }
    return IndexReview(actor,docs,pairs,data.get("truncated") as Boolean)
}

@Composable
internal fun KnowledgeIndexReview(api:NativeApi, workspace:String, foreground:Boolean, back:()->Unit) {
    if(!foreground)return
    var inspection by remember { mutableStateOf<Pair<String,String>?>(null) }
    inspection?.let { (kind,id) ->
        KnowledgeLifecyclePanel(api,workspace,foreground,kind,id,null){inspection=null}
        return
    }
    val scope=rememberCoroutineScope()
    var busy by remember { mutableStateOf(false) }
    var message by remember { mutableStateOf("") }
    var review by remember { mutableStateOf<IndexReview?>(null) }
    var selected by remember { mutableStateOf<IndexSource?>(null) }

    fun load(source:IndexSource?=null){
        if(busy)return
        val reviewedActor=review?.actor
        review=null
        selected=null
        busy=true
        message=""
        scope.launch {
            try {
                val actor=api.approvalIdentity()
                if(source==null){
                    val data=api.knowledge(workspace,"consolidate",JSONObject()) as JSONObject
                    review=decodeIndexReview(data,workspace,actor)
                }else{
                    require(actor==reviewedActor && source.publication!=null)
                    val fields=JSONObject().put("document_id",source.id).put("revision",source.revision)
                        .put("publication_id",source.publication).put("confirm",true)
                    val receipt=api.knowledge(workspace,"invalidate_index",fields) as JSONObject
                    require(receipt.indexID("actor_id")==actor && receipt.indexID("workspace_id")==workspace &&
                        receipt.indexID("document_id")==source.id && receipt.indexID("publication_id")==source.publication &&
                        receipt.get("revision")==source.revision && receipt.get("reused") is Boolean)
                    message="The reviewed index was cleared. A later rebuild is unaffected."
                }
            }catch(cancel:CancellationException){throw cancel} catch(_:Exception){
                message=if(source==null)"Review unavailable. Check local semantic knowledge settings."
                    else "Index change unconfirmed. Review current indexes before another change."
            }finally{busy=false}
        }
    }
    LazyColumn(verticalArrangement=Arrangement.spacedBy(8.dp)){
        item{
            TextButton(back,enabled=!busy){Text("Back")}
            OutlinedButton({load()},enabled=!busy){Text("Review duplicates and local indexes")}
            if(busy)LinearProgressIndicator()
            if(message.isNotEmpty())Text(message)
        }
        review?.let { data ->
            item{
                Text("Exact copies and similar documents at 85% or higher. No sources were changed.")
                if(data.truncated)Text("Only a subset of sources or matches is shown.")
                if(data.pairs.isEmpty())Text("No matches found in this review.")
            }
            items(data.pairs){ pair ->
                Text(if(pair.exact)"Exact copy" else "%.1f%% similarity".format(pair.score*100))
                for(id in listOf(pair.left,pair.right)){
                    TextButton({inspection=pair.kind to id}){Text((data.docs[id]?.title ?: pair.kind)+" · "+id)}
                }
            }
            item{Text("Clearing an index keeps the document and keyword search. Rebuild to restore semantic search.")}
            items(data.docs.values.filter { it.publication!=null }){ source ->
                TextButton({selected=source}){Text("Clear index… "+source.title+" · "+source.id)}
            }
        }
    }
    selected?.let { source ->
        AlertDialog(onDismissRequest={selected=null},title={Text("Clear this local index?")},
            text={Text(source.title+" · "+source.id)},
            confirmButton={TextButton({load(source)}){Text("Clear index")}},
            dismissButton={TextButton({selected=null}){Text("Cancel")}})
    }
}
